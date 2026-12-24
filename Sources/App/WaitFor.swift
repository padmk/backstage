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

func waitFor(app: AppIdentity, params: JSON, connection: Connection) throws -> JSON {
  let text = try nonEmptyString(params, "text")
  let role = params["role"] as? String
  let gone = params["gone"] as? Bool == true
  let timeout = min(max((params["timeout"] as? NSNumber)?.doubleValue ?? 10, 0.5), maxWaitSeconds)
  let session = connection.session
  var read = params
  for key in ["text", "role", "gone", "timeout"] { read[key] = nil }
  let started = Date()
  var lookedAtPicture = Date.distantPast
  var picture = PictureLook.unknown
  // One picture in which the text was not recognized does not show that it is gone.
  var missedBefore = false
  var pictureMisses = 0
  var allRowsAt = Date().addingTimeInterval(allRowsGapSeconds)
  // One that took until after the end is not made again.
  var hasReadAllRowsLast = false
  // Whether the last read of all rows was cut short; what it left out no later look at the rows in view tells.
  var rowsWereCut = false
  // A window behind the front one that was there before, such as an older one with "Done", does not show that what is waited for
  // has come, unless it was seen without it. Otherwise it counts once the time is up.
  var others = OlderWindows(app: app)
  let watch = ChangeWatch(app: app)
  let shown = ShownForRequest(app)
  defer { shown.end() }
  // Numbers from here on were given out by this wait's looks.
  let mintedFrom = session.table.nextFreeNumber
  while true {
    try connection.throwIfStopped()
    shown.endIfUnlocked()
    let readAt = Date()
    // The time may run out during a look that still left something for the end, so only one begun after it is the last.
    let isLast = readAt.timeIntervalSince(started) >= timeout
    // On a locked screen the text is looked for in the window's picture.
    if worksInLockedWindows(), role == nil, worksOnLockedWindows("get_window_state", params: read) {
      let found = try AppLocks.with(app.bundleId, connection: connection) {
        try AccessGate.require(app, session: session)
        try requireSameProcess(app)
        shown.begin()
        return try lockedLine(containing: text, app: app, params: read, onlyFront: gone) { number, says in
          others.note(number, says: says, looksNeeded: 2)
          return isLast || others.isNews(number)
        }
      }
      let waited = Int(Date().timeIntervalSince(started) * 1000)
      let isDone = gone ? found == nil && missedBefore : found != nil
      let mayBeGone = gone && found == nil && !missedBefore
      missedBefore = found == nil
      guard isDone || isLast else {
        sleep(seconds: max(0, min(pollSeconds, timeout - Date().timeIntervalSince(started))))
        continue
      }
      var result: JSON = ["found": found != nil, "waited_ms": waited]
      if let found { result["line"] = found.line.shown }
      if let other = found?.otherWindow { (result["window"], result["note"]) = (other, "This is in another window than the one in front.") }
      if !isDone { result["timed_out"] = true }
      if mayBeGone { result["note"] = missedOnceNote }
      return result
    }
    let (line, complete, opaque, saysNothing, isOld): (String?, Bool, Bool, Bool, Bool) = try AppLocks.with(app.bundleId, connection: connection) {
      try AccessGate.require(app, session: session)
      try requireSameProcess(app)
      serve(app, in: session)
      try requireScreenUnlocked("get_window_state", params: read, app: app, session: session, byPicture: false)
      let look = try readTree(app: app, params: read, session: session, shownToAgent: false, includeHeader: false)
      var tree = look.tree
      var match = lineSaying(text, role: role, in: tree)
      // A filter may have made the list short enough to be read whole.
      if tree.shortLists.isEmpty { rowsWereCut = false }
      // A long list shows only its rows in view. Reading the others slows the app down, so that is not done at every look,
      // except to tell that the text is gone.
      if match == nil, !tree.shortLists.isEmpty, gone || (Date() >= allRowsAt || isLast) && !hasReadAllRowsLast {
        let began = Date()
        tree = try readTree(app: app, params: read, session: session, shownToAgent: false, includeHeader: false, allRows: true).tree
        match = lineSaying(text, role: role, in: tree)
        rowsWereCut = tree.partialReason != nil
        hasReadAllRowsLast = Date().timeIntervalSince(started) >= timeout
        allRowsAt = Date().addingTimeInterval(max(allRowsGapSeconds, 5 * Date().timeIntervalSince(began)))
      }
      settleLook(tree, shownLine: gone || look.mayBeOld ? nil : match, mintedFrom: mintedFrom, pid: app.pid, table: session.table)
      // Beyond the window itself and its title bar.
      let saysNothing = !tree.nodes.contains { $0.depth > 0 && $0.role != kAXStaticTextRole && $0.subrole == nil && !$0.texts.isEmpty }
        && tree.nodes.filter { $0.role == kAXStaticTextRole }.count <= 1
      return (match, tree.partialReason == nil && !rowsWereCut, isOpaque(tree), saysNothing, look.mayBeOld)
    }
    // Not at once: what the front window is about to show must not be taken from another one that says the same.
    if line == nil, !gone, read["window"] == nil, read["root"] == nil, read["menu_bar"] as? Bool != true, read["menu_extras"] as? Bool != true, isLast || Date().timeIntervalSince(started) >= otherWindowsAfterSeconds {
      let other = try AppLocks.with(app.bundleId, connection: connection) {
        try AccessGate.require(app, session: session)
        try requireSameProcess(app)
        return try otherWindowSaying(text, role: role, app: app, session: session, mintedFrom: mintedFrom, others: &others, isLast: isLast)
      }
      if let other {
        return ["found": true, "waited_ms": Int(Date().timeIntervalSince(started) * 1000), "line": other.line, "window": other.title, "note": "This is in another window than the one in front."]
      }
    }
    // A view that shows no elements can still show the text.
    if line == nil, role == nil, opaque, isLast || Date().timeIntervalSince(lookedAtPicture) >= (pictureMisses == 1 ? pollSeconds : pictureSeconds) {
      lookedAtPicture = Date()
      // Taking it may move a window for a moment, so no other request may work in the app meanwhile. Reading it holds up nobody.
      let image = try AppLocks.with(app.bundleId, connection: connection) {
        try AccessGate.require(app, session: session)
        try requireSameProcess(app)
        return currentPicture(of: app, params: read)
      }
      picture = pictureShows(text, in: image)
      pictureMisses = if case .nothing = picture { pictureMisses + 1 } else { 0 }
      if !gone, case .text(let seen) = picture {
        return ["found": true, "waited_ms": Int(Date().timeIntervalSince(started) * 1000), "text": seen.text, "frame": seen.json["frame"] ?? []]
      }
    }
    let showsInPicture = if opaque, case .text = picture { true } else { false }
    // A canvas whose picture cannot be read leaves open whether the text is gone.
    let isUnclear = if gone, opaque, saysNothing, role == nil, case .unknown = picture { true } else { false }
    let mayBeMissed = if gone, opaque, role == nil, case .nothing = picture { pictureMisses < 2 } else { false }
    let waited = Int(Date().timeIntervalSince(started) * 1000)
    // A read cut short may have missed the text, so only a complete one shows it is gone. One that may be old shows neither.
    if line != nil ? !gone && !isOld : gone && complete && !showsInPicture && !isUnclear && !mayBeMissed && !isOld {
      var result: JSON = ["found": !gone, "waited_ms": waited]
      if let line { result["line"] = line.trimmingCharacters(in: .whitespaces) }
      return result
    }
    // A look for what is gone reads everything, so another one would tell no more.
    if isLast || gone && !mayBeMissed && Date().timeIntervalSince(started) >= timeout {
      var result: JSON = ["found": line != nil || showsInPicture, "timed_out": true, "waited_ms": waited]
      if !complete || others.wereCut { result["note"] = "The app answered only in part, so whether the text is there is not certain. Read a smaller area with root." }
      if isOld || others.hasUnseen, !gone || isOld { result["note"] = oldTreeNote }
      if mayBeMissed { result["note"] = missedOnceNote }
      if isUnclear { result["note"] = "This view shows no elements and its picture could not be read, so whether the text is gone is not certain. Check with screenshot." }
      return result
    }
    guard let watch else {
      sleep(seconds: pollSeconds)
      continue
    }
    let deadline = min(Date().addingTimeInterval(watch.appNotifies && !mayBeMissed ? notifyingPollSeconds : pollSeconds),
                       started.addingTimeInterval(timeout))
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

private func lineSaying(_ text: String, role: String?, in tree: RenderedTree) -> String? {
  // What the window says, and none of the words the line adds, such as those about a list's rows. Numbers are told only there.
  let candidates = zip(tree.nodes, tree.lines).filter { node, line in
    (node.texts.contains { $0.localizedCaseInsensitiveContains(text) } || line.contains("value=\"\(text)\"")) && (role.map { hasRole(line, $0) } ?? true)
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

  init(app: AppIdentity) { self.init(Set(serverWindows().filter { $0.pid == app.pid }.map(\.id))) }

  init(_ older: Set<CGWindowID>) { self.older = older }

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
  var depth = tree.nodes[index].depth
  for above in tree.nodes.indices.prefix(index).reversed() where tree.nodes[above].depth < depth {
    if tree.shortLists.contains(above) { return true }
    depth = tree.nodes[above].depth
  }
  return false
}

// The first window behind the front one that says it and is new or did not say it before. Once the time is up any counts.
private func otherWindowSaying(_ text: String, role: String?, app: AppIdentity, session: AgentSession, mintedFrom: Int,
                               others: inout OlderWindows, isLast: Bool) throws -> (line: String, title: String)? {
  let end = Date().addingTimeInterval(otherWindowsSeconds)
  let windows = windows(of: AXUIElementCreateApplication(app.pid))
  var seen = RenderedTree(lines: [])
  var found: (line: String, title: String)?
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
      if isLast || others.isNews(number, inRow: isInShortList(line, of: tree)) { found = (line, read.root.flatMap { stringAttribute($0, kAXTitleAttribute) } ?? "") }
    } else if !tree.shortLists.isEmpty {
      withMoreRows.append(index)
      if let number, tree.partialReason == nil { others.noteBesidesRows(number) }
    } else if let number, tree.partialReason == nil {
      others.note(number, says: false)
    }
  }
  if isLast, windows.count > maxOtherWindows + 1 { others.wereCut = true }
  for index in 1..<max(1, min(windows.count, maxOtherWindows + 1)) where found == nil { try look(at: index, allRows: false) }
  // Reading all rows takes long, so it is left for the end.
  if isLast { for index in withMoreRows where found == nil { try look(at: index, allRows: true) } }
  // Once for all of them, so the number of the line that is told stays.
  settleLook(seen, shownLine: found?.line, mintedFrom: mintedFrom, pid: app.pid, table: session.table)
  return found.map { ($0.line.trimmingCharacters(in: .whitespaces), $0.title) }
}

// Each look numbers the elements it meets, and apps such as System Settings hand out new ones on every read. A look
// keeps the numbers of what it saw, so the next look of an unchanged window gives out none, and gives up those that
// earlier looks of the same wait (from `mintedFrom` on) gave to elements no longer there, so looks neither push out
// the numbers the agent holds nor use up the session's range. The line the reply shows counts as read as the look saw
// it, so acting on its element right after is not refused as stale.
func settleLook(_ tree: RenderedTree, shownLine: String?, mintedFrom: Int, pid: pid_t, table: ElementTable) {
  if let shown = shownLine.flatMap(number(ofLine:)), let fingerprint = tree.fingerprints[shown] {
    table.acknowledge([shown: fingerprint])
  }
  table.forget(numbersFrom: mintedFrom, pid: pid, keeping: Set(tree.lines.compactMap(number(ofLine:))))
}

// Whether a tree line's element has this role or subrole: Button matches "Button" and "Row(Button)", not
// "PopUpButton" or a title that mentions buttons.
private func hasRole(_ line: String, _ role: String) -> Bool {
  let words = line.split(separator: " ", maxSplits: 2)
  guard words.count >= 2 else { return false }
  return words[1].split(whereSeparator: { $0 == "(" || $0 == ")" }).contains { $0.caseInsensitiveCompare(role) == .orderedSame }
}

private enum PictureLook {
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
