// Waiting until something shows in a window, or stops showing: a dialog, a result, a progress bar going away.
// Each look reads the window under the app's lock and lets go of it between looks, so other agents working in the
// same app are not held up while one waits.

import ApplicationServices
import Foundation

private let maxWaitSeconds = 30.0
private let allRowsGapSeconds = 2.0
private let otherWindowsAfterSeconds = 1.5
private let otherWindowsSeconds = 1.5
// An app that reports its changes is read again as soon as it reports one (those that arrive during a read lead to
// one more), and otherwise this often in case it changed without saying so; one that never has is read every
// pollSeconds.
private let pollSeconds = 0.25
private let notifyingPollSeconds = 1.0
// An app that never stops notifying, for example while it animates, is read at most this often.
private let minReadGapSeconds = 0.05
private let pictureSeconds = 1.0

private let missedOnceNote = "The last picture did not show the text, and recognition misses one now and then, so it is probably gone. Check with screenshot."
private let unreadPictureNote = "This view shows no elements and its picture could not be read, so whether the text is gone is not certain. Check with screenshot."
private let partialNote = "The app answered only in part, so whether the text is there is not certain. Read a smaller area with root."

// What one look tells about the text.
enum TextLook {
  // The fields tell where, for the reply.
  case shown(JSON)
  case absent
  // One picture in which the text was not recognized does not show that it is gone.
  case missedOnce
  // Nothing that ends the wait. `seen` is for text that did show, in a window that may tell old things.
  case unsure(String, seen: Bool = false)
}

func waitFor(app: AppIdentity, params: JSON, connection: Connection) throws -> JSON {
  let timeout = min(max((params["timeout"] as? NSNumber)?.doubleValue ?? 10, 0.5), maxWaitSeconds)
  let end = Date().addingTimeInterval(timeout)
  var wait = try TextWait(app: app, params: params, connection: connection, end: end)
  let watch = ChangeWatch(app: app)
  let shown = ShownForRequest(app)
  defer { shown.end() }
  while true {
    try connection.throwIfStopped()
    shown.endIfUnlocked()
    let readAt = Date()
    // The time may run out during a look that still left something for the end, so only one begun after it is the last.
    let isLast = readAt >= end
    // On a locked screen the text is looked for in the window's picture.
    let isLocked = wait.role == nil && worksInLockedWindows() && worksOnLockedWindows("get_window_state", params: wait.scope)
    let look: TextLook
    do {
      look = try isLocked ? wait.lookWhileLocked(isLast: isLast, showing: shown) : wait.look(isLast: isLast)
    } catch let error as HelperError where error.code == "window_not_found" && !wait.gone && !isLast {
      // The window may be on its way. For what is to go, one that is not there may as well be a wrong title.
      look = .absent
    }

    var reply: JSON = ["found": false, "waited_ms": Int((Date().timeIntervalSince(end) + timeout) * 1000)]
    var isMissedOnce = false
    switch look {
    case .shown(let fields):
      reply.merge(fields) { _, new in new }
      reply["found"] = true
      if !wait.gone { return reply }
    case .absent:
      if wait.gone { return reply }
    case .missedOnce:
      isMissedOnce = true
      reply["note"] = missedOnceNote
    case .unsure(let note, let seen):
      reply["found"] = seen
      reply["note"] = note
    }
    // A look for what is gone reads everything, so another one would tell no more.
    if isLast || wait.gone && !isMissedOnce && Date() >= end {
      reply["timed_out"] = true
      return reply
    }

    guard let watch, !isLocked else {
      sleep(seconds: max(0, min(pollSeconds, end.timeIntervalSinceNow)))
      continue
    }
    let deadline = min(Date().addingTimeInterval(watch.appNotifies && !isMissedOnce ? notifyingPollSeconds : pollSeconds), end)
    let seen = watch.count
    // In steps of pollSeconds at most, so a cancel is noticed.
    while watch.count == seen, Date() < deadline {
      try connection.throwIfStopped()
      watch.wait(until: min(Date().addingTimeInterval(pollSeconds), deadline))
    }
    let earliest = min(readAt.addingTimeInterval(minReadGapSeconds), deadline)
    while Date() < earliest { watch.wait(until: earliest) }
  }
}

// What the looks of one wait look for, and what they keep for the next one.
private struct TextWait {
  let app: AppIdentity
  let text: String
  let role: String?
  let gone: Bool
  // Where to look, as a read takes it.
  let scope: JSON
  private let connection: Connection
  private let end: Date
  private var session: AgentSession { connection.session }
  private let started = Date()
  // Numbers newly minted by this wait's own looks across front and secondary windows, so retiring disappeared
  // elements neither churns across phases nor discards numbers shown to another connection sharing this session.
  private var numbers = WaitNumberTracker()

  private var picture = PictureLook.unknown
  private var pictureAt = Date.distantPast
  // How many pictures in a row did not show it.
  private var pictureMisses = 0
  private var allRowsAt = Date().addingTimeInterval(allRowsGapSeconds)
  // One that took until after the end is not made again.
  private var hasReadAllRowsLast = false
  // Whether the last read of all rows was cut short; what it left out no later look at the rows in view tells.
  private var rowsWereCut = false
  // A window behind the front one that was there before, such as an older one with "Done", does not show that what is waited for
  // has come, unless it was seen without it or the agent's last action worked in it. Otherwise the reply only mentions it once the time is up.
  private var others: OlderWindows

  init(app: AppIdentity, params: JSON, connection: Connection, end: Date) throws {
    self.app = app
    text = try nonEmptyString(params, "text")
    role = params["role"] as? String
    gone = params["gone"] as? Bool == true
    scope = params.filter { !["text", "role", "gone", "timeout"].contains($0.key) }
    self.connection = connection
    self.end = end
    others = OlderWindows(app: app, actedIn: connection.session.lock.withLock { connection.session.actedWindows[app.pid] })
  }

  private func underLock<Result>(_ body: () throws -> Result) throws -> Result {
    try AppLocks.with(app.bundleId, connection: connection) {
      try AccessGate.require(app, session: session)
      try requireSameProcess(app)
      return try body()
    }
  }

  mutating func lookWhileLocked(isLast: Bool, showing shown: ShownForRequest) throws -> TextLook {
    var older: LockedWindow?
    let found = try underLock {
      shown.begin()
      return try lockedLine(containing: text, app: app, params: scope, onlyFront: gone) { window, says in
        others.note(window.number, says: says, looksNeeded: 2)
        if isLast, says, older == nil { older = window }
        return others.isNews(window.number)
      }
    }
    pictureMisses = found == nil ? pictureMisses + 1 : 0
    if found == nil, let older { return .unsure(saidBefore(in: older.title)) }
    guard let found else { return gone && pictureMisses < 2 ? .missedOnce : .absent }
    var fields: JSON = ["line": found.line.shown]
    if let other = found.otherWindow { fields.merge(inOtherWindow(other)) { _, new in new } }
    return .shown(fields)
  }

  mutating func look(isLast: Bool) throws -> TextLook {
    let read = try underLock { try readElements(isLast: isLast) }
    let isWholeApp = ["window", "root"].allSatisfy { scope[$0] == nil } && ["menu_bar", "menu_extras"].allSatisfy { scope[$0] as? Bool != true }
    var older: String?
    // Not at once: what the front window is about to show must not be taken from another one that says the same.
    if read.line == nil, !gone, isWholeApp, isLast || Date().timeIntervalSince(started) >= otherWindowsAfterSeconds,
       let other = try underLock({ try lineInOtherWindow(isLast: isLast) }) {
      if other.isNews { return .shown(["line": other.line].merging(inOtherWindow(other.title)) { _, new in new }) }
      older = saidBefore(in: other.title)
    }
    // A view that shows no elements can still show the text.
    let isPictured = role == nil && isOpaque(read.tree)
    if read.line == nil, isPictured, isLast || Date().timeIntervalSince(pictureAt) >= (pictureMisses == 1 ? pollSeconds : pictureSeconds) {
      pictureAt = Date()
      // Taking it may move a window for a moment, so no other request may work in the app meanwhile. Reading it holds up nobody.
      picture = pictureShows(text, in: try underLock { currentPicture(of: app, params: scope) })
      pictureMisses = if case .nothing = picture { pictureMisses + 1 } else { 0 }
    }
    if let line = read.line {
      // Its number was given up when it is waited to be gone.
      return read.isOld ? .unsure(oldTreeNote, seen: true) : .shown(gone ? [:] : ["line": line.trimmingCharacters(in: .whitespaces)])
    }
    let judged = judgeMissing(gone: gone, picture: isPictured ? picture : nil, pictureMisses: pictureMisses, saysNothing: saysNothing(read.tree),
                              isOld: read.isOld || others.hasUnseen, isComplete: read.isComplete && !others.wereCut)
    if case .shown = judged { return judged }
    return older.map { .unsure($0) } ?? judged
  }

  private mutating func readElements(isLast: Bool) throws -> (line: String?, tree: RenderedTree, isComplete: Bool, isOld: Bool) {
    serve(app, in: session)
    try requireScreenUnlocked("get_window_state", params: scope, app: app, session: session, byPicture: false)
    let beforeRead = session.table.nextFreeNumber
    let look = try readTree(app: app, params: scope, session: session, shownToAgent: false, includeHeader: false)
    var tree = look.tree
    var line = lineSaying(text, role: role, in: tree)
    // A filter may have made the list short enough to be read whole.
    if tree.shortLists.isEmpty { rowsWereCut = false }
    // A long list shows only its rows in view. Reading the others slows the app down, so that is not done at every look,
    // except to tell that the text is gone.
    if line == nil, !tree.shortLists.isEmpty, gone || (Date() >= allRowsAt || isLast) && !hasReadAllRowsLast {
      let began = Date()
      tree = try readTree(app: app, params: scope, session: session, shownToAgent: false, includeHeader: false, allRows: true).tree
      line = lineSaying(text, role: role, in: tree)
      rowsWereCut = tree.partialReason != nil
      hasReadAllRowsLast = Date() >= end
      allRowsAt = Date().addingTimeInterval(max(allRowsGapSeconds, 5 * Date().timeIntervalSince(began)))
    }
    numbers.settle(tree, phase: .front, shownLine: gone || look.mayBeOld ? nil : line, mintedFrom: beforeRead, pid: app.pid, table: session.table)
    return (line, tree, tree.partialReason == nil && !rowsWereCut, look.mayBeOld)
  }

  // The first window behind the front one that says it and is new or did not say it before. Once the time is up, any that
  // says it when there is none.
  private mutating func lineInOtherWindow(isLast: Bool) throws -> (line: String, title: String, isNews: Bool)? {
    let beforeRead = session.table.nextFreeNumber
    let end = Date().addingTimeInterval(otherWindowsSeconds)
    let windows = windows(of: AXUIElementCreateApplication(app.pid))
    var seen = RenderedTree(lines: [])
    var found: (line: String, title: String, isNews: Bool)?
    var withMoreRows: [Int] = []
    func look(at index: Int, allRows: Bool) throws {
      try currentConnection()?.throwIfStopped()
      let left = end.timeIntervalSinceNow
      // try?: a window that closed meanwhile, or does not answer, has nothing to tell.
      guard left > 0, let read = try? readTree(app: app, params: ["window": index], session: session, shownToAgent: false, seconds: left, includeHeader: false, allRows: allRows) else {
        others.wereCut = isLast
        return
      }
      guard !read.mayBeOld else { return others.hasUnseen = true }
      let tree = read.tree, number = read.root.flatMap(windowNumber(of:)), line = lineSaying(text, role: role, in: tree)
      if isLast, line == nil, tree.partialReason != nil, allRows || tree.shortLists.isEmpty { others.wereCut = true }
      seen.lines += tree.lines
      seen.fingerprints.merge(tree.fingerprints) { first, _ in first }
      if let line {
        if let number { others.note(number, says: true) }
        let isNews = others.isNews(number, inRow: isInShortList(line, of: tree))
        if isNews || isLast && found == nil { found = (line, read.root.flatMap { stringAttribute($0, kAXTitleAttribute) } ?? "", isNews) }
      } else if !tree.shortLists.isEmpty {
        withMoreRows.append(index)
        if let number, tree.partialReason == nil { others.noteBesidesRows(number) }
      } else if let number, tree.partialReason == nil {
        others.note(number, says: false)
      }
    }
    if isLast, windows.count > maxOtherWindows + 1 { others.wereCut = true }
    for index in 1..<max(1, min(windows.count, maxOtherWindows + 1)) where found?.isNews != true { try look(at: index, allRows: false) }
    // Reading all rows takes long, so it is left for the end.
    if isLast { for index in withMoreRows where found?.isNews != true { try look(at: index, allRows: true) } }
    // Once for all of them, so the number of the line that is told stays.
    numbers.settle(seen, phase: .otherWindows, shownLine: found?.line, mintedFrom: beforeRead, pid: app.pid, table: session.table)
    return found.map { ($0.line.trimmingCharacters(in: .whitespaces), $0.title, $0.isNews) }
  }
}

private func inOtherWindow(_ title: String) -> JSON { ["window": title, "note": "This is in another window than the one in front."] }

private func saidBefore(in title: String) -> String {
  "Only the window \"\(title)\" behind the front one says it, and it may have said so before the wait began. If that is what you wait for, go on."
}

// Whether the window has nothing to say beyond itself and its title bar.
private func saysNothing(_ tree: RenderedTree) -> Bool {
  !tree.nodes.contains { $0.depth > 0 && $0.role != kAXStaticTextRole && $0.subrole == nil && !$0.texts.isEmpty }
    && tree.nodes.filter { $0.role == kAXStaticTextRole }.count <= 1
}

// What it means that no element says the text. `picture` is that of a view without elements.
func judgeMissing(gone: Bool, picture: PictureLook?, pictureMisses: Int, saysNothing: Bool, isOld: Bool, isComplete: Bool) -> TextLook {
  switch picture {
  case .text(let seen): return .shown(["text": seen.text, "frame": seen.json["frame"] ?? []])
  // A canvas whose picture cannot be read leaves open whether the text is gone.
  case .unknown where gone && saysNothing: return .unsure(unreadPictureNote)
  case .nothing where gone && pictureMisses < 2: return .missedOnce
  case .unknown, .nothing, nil: break
  }
  if isOld { return .unsure(oldTreeNote) }
  // A read cut short may have missed the text.
  return isComplete ? .absent : .unsure(partialNote)
}

func lineSaying(_ text: String, role: String?, in tree: RenderedTree) -> String? {
  // What the window says, and none of the words the line adds, such as those about a list's rows. Numbers are told only there.
  let candidates = zip(tree.nodes, tree.lines).filter { node, line in
    (node.texts.contains { $0.localizedCaseInsensitiveContains(text) } || line.contains("value=\"\(text)\"")) && (role.map(node.hasRole) ?? true)
  }.map(\.1)
  // A title or value that is the text itself wins over one that only contains it, so OK finds the OK button
  // rather than a Look button above it.
  let exact = "\"\(text)\""
  return candidates.first { $0.localizedCaseInsensitiveContains(exact) } ?? candidates.first
}

// The windows an app had as a wait began, and which of them were seen without the text since.
struct OlderWindows {
  private let older: Set<CGWindowID>
  // How many looks in a row did not find it.
  private var misses: [CGWindowID: Int] = [:]
  private var silent = Set<CGWindowID>()
  // Whether one of them told only what may be old, which counts for nothing.
  var hasUnseen = false
  // Whether the last look left some of them out or read them only in part.
  var wereCut = false
  // Those that did not say it, except maybe in a row out of view.
  private var silentBesidesRows = Set<CGWindowID>()

  init(app: AppIdentity, actedIn window: CGWindowID?) { self.init(Set(serverWindows().filter { $0.pid == app.pid }.map(\.id)), actedIn: window) }

  init(_ older: Set<CGWindowID>, actedIn window: CGWindowID? = nil) { self.older = older.filter { $0 != window } }

  // Recognition misses a text now and then, so a picture needs a second look.
  mutating func note(_ number: CGWindowID, says: Bool, looksNeeded: Int = 1) {
    misses[number] = says ? 0 : misses[number, default: 0] + 1
    if misses[number, default: 0] >= looksNeeded { silent.insert(number) }
  }

  mutating func noteBesidesRows(_ number: CGWindowID) { silentBesidesRows.insert(number) }

  func isNews(_ number: CGWindowID?, inRow: Bool = false) -> Bool {
    number.map { !older.contains($0) || silent.contains($0) || !inRow && silentBesidesRows.contains($0) } == true
  }
}

// Whether the line is in a list of which only the rows in view were read.
func isInShortList(_ line: String, of tree: RenderedTree) -> Bool {
  guard let index = tree.lines.firstIndex(of: line) else { return false }
  return TargetFinder(nodes: tree.nodes).mayBeInUnreadRow(.one(index), lists: tree.shortLists)
}

// Tracks element numbers newly minted by one wait across its front-window and other-window looks.
// Only numbers minted by this wait and never shown to any agent are retired when they disappear from both phases,
// so concurrent connections sharing one session keep their numbers and alternating phases do not churn.
struct WaitNumberTracker {
  enum Phase { case front, otherWindows }

  private var owned = Set<Int>()
  private var front = Set<Int>()
  private var otherWindows = Set<Int>()

  mutating func settle(_ tree: RenderedTree, phase: Phase, shownLine: String?, mintedFrom: Int, pid: pid_t, table: ElementTable) {
    let newlyMinted = table.unshownNumbers(from: mintedFrom, to: table.nextFreeNumber, pid: pid)
    owned.formUnion(newlyMinted)
    if let shown = shownLine.flatMap(number(ofLine:)), let fingerprint = tree.fingerprints[shown] {
      table.acknowledge([shown: fingerprint])
      owned.remove(shown)
    }
    let current = Set(tree.lines.compactMap(number(ofLine:)))
    switch phase {
    case .front: front = current
    case .otherWindows: otherWindows = current
    }
    let keeping = front.union(otherWindows)
    table.forgetUnshown(owned, pid: pid, keeping: keeping)
    owned.formIntersection(keeping)
  }
}

// Convenience wrapper kept for single-phase callers and tests.
func settleLook(_ tree: RenderedTree, shownLine: String?, mintedFrom: Int, pid: pid_t, table: ElementTable) {
  var tracker = WaitNumberTracker()
  tracker.settle(tree, phase: .front, shownLine: shownLine, mintedFrom: mintedFrom, pid: pid, table: table)
}

enum PictureLook {
  case text(RecognizedLine), nothing
  // No picture, or none that could be read.
  case unknown
}

private func currentPicture(of app: AppIdentity, params: JSON) -> CGImage? {
  guard permissionState(.screenRecording) == .granted, params["menu_bar"] == nil, params["root"] == nil,
        // try?: a picture that cannot be taken says nothing, and the wait goes on. An old one says nothing of now.
        let picture = try? captureImage(app: app, window: selectWindow(applicationElement(app), params: params)), !picture.mayBeOld else { return nil }
  return picture.image
}

private func pictureShows(_ text: String, in image: CGImage?) -> PictureLook {
  // try?: one that cannot be read says nothing either.
  guard let image, let lines = try? recognizedLines(in: image) else { return .unknown }
  return lines.first { plain($0.text).contains(plain(text)) }.map(PictureLook.text) ?? .nothing
}
