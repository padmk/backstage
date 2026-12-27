// What agents see of an app over time: reads that report only what changed since the last one, actions followed by
// a report of their effect once the app has settled, and one request at a time per app across all sessions.

import AppKit
import ApplicationServices
import Synchronization

// The longest an action waits for the app to settle, for example while it shows a spinner.
private let settleLimitSeconds = 5.0
// Each read while waiting gets at most this long, so a slow app cannot hold the reply for the full read limit.
private let pollReadSeconds = 2.0

// An app that has not changed within this time after an action is taken to have ignored it.
private let firstChangeSeconds = 1.0

// For an app that reports its changes through Accessibility notifications, reads follow them: a read once they
// pause, and a last one to confirm. An action can take effect later than the app's first answer, so the wait for a
// first change stays firstChangeSeconds.
private let noticePauseSeconds = 0.05
// While notifications keep coming, a read at least this often, so a busy app is still compared.
private let readEverySeconds = 0.25
// After a change, the app counts as settled when a read this much later shows the same.
private let confirmSeconds = 0.1
// Before a first change, a read at least this often, also when the app reports nothing.
private let silentSeconds = 0.25

// For an app that has never sent one, and when notifications cannot be watched, reads on a fixed beat instead.
private let pollSeconds = 0.1
private let quietSeconds = 0.2
// The agent's own last read stands for the state before an action this long; after that the state is read again.
private let baselineSeconds = 30.0
private let baselineReadSeconds = 1.5
// A window that opened is shown this far.
private let maxNewWindowLines = 60
// The last reads a session keeps for change reports, across the apps it works in.
private let maxRememberedReads = 32

// Two agents acting in the same app would interleave their clicks and keys and misread each other's effects, so
// each request that reads or acts in an app holds that app's lock until its report is done. Other apps go on. The
// lock is the bundle id's, so an operation that starts a closed app holds the same lock as window work in it.
enum AppLocks {
  private static let locks = Mutex<[String: NSLock]>([:])

  // The apps whose lock the running request holds, so a step of a plan that takes it again goes on. A request runs on one
  // thread from start to end.
  private static let heldKey = "backstage.held-app-locks"

  static func with<T>(_ bundleId: String, connection: Connection, _ body: () throws -> T) throws -> T {
    let thread = Thread.current.threadDictionary
    let held = thread[heldKey] as? Set<String> ?? []
    if held.contains(bundleId) { return try body() }
    let lock = locks.withLock { locks -> NSLock in
      if let known = locks[bundleId] { return known }
      let made = NSLock()
      locks[bundleId] = made
      return made
    }
    // Waiting for another agent stays cancellable and ends at the deadline.
    while !lock.lock(before: Date().addingTimeInterval(0.1)) { try connection.throwIfStopped() }
    thread[heldKey] = held.union([bundleId])
    defer {
      PeekingWindow.requestEnded(bundleId)
      thread[heldKey] = held
      lock.unlock()
    }
    // The wait may have outlasted the deadline or a cancel, or the lock came at once after both; nothing has acted yet.
    try connection.throwIfStopped()
    return try body()
  }
}

private let watchedNotifications = [
  kAXValueChangedNotification, kAXUIElementDestroyedNotification, kAXCreatedNotification, kAXTitleChangedNotification,
  kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
  kAXWindowCreatedNotification, kAXSheetCreatedNotification, kAXLayoutChangedNotification, kAXResizedNotification,
  kAXSelectedChildrenChangedNotification, kAXSelectedRowsChangedNotification, kAXSelectedTextChangedNotification,
  kAXRowCountChangedNotification, kAXMenuOpenedNotification, kAXMenuClosedNotification,
]

// The Accessibility notifications an app sends while an action takes effect, delivered on the thread that made the
// watch, in a run loop mode of its own, so nothing else runs while it waits.
final class ChangeWatch {
  // Apps seen sending a notification, whose silence therefore means nothing changed.
  private static let notifying = Mutex(Set<String>())

  let bundleId: String
  private let observer: AXObserver
  private let application: AXUIElement
  private var registered: [String] = []
  private let runLoop = CFRunLoopGetCurrent()!
  private let mode = CFRunLoopMode("backstage.change-watch" as CFString)
  private(set) var count = 0
  private(set) var lastAt = Date.distantPast

  init?(app: AppIdentity) {
    var made: AXObserver?
    let callback: AXObserverCallback = { _, _, _, context in
      guard let context else { return }
      Unmanaged<ChangeWatch>.fromOpaque(context).takeUnretainedValue().noticed()
    }
    guard AXObserverCreate(app.pid, callback, &made) == .success, let made else { return nil }
    bundleId = app.bundleId
    observer = made
    application = AXUIElementCreateApplication(app.pid)
    let context = Unmanaged.passUnretained(self).toOpaque()
    let added = watchedNotifications.filter { AXObserverAddNotification(observer, application, $0 as CFString, context) == .success }
    guard !added.isEmpty else { return nil }
    registered = added
    CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(observer), mode)
  }

  deinit {
    for name in registered { AXObserverRemoveNotification(observer, application, name as CFString) }
    CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(observer), mode)
  }

  private func noticed() {
    if count == 0 { _ = Self.notifying.withLock { $0.insert(bundleId) } }
    count += 1
    lastAt = Date()
  }

  // Whether the app's notifications can be relied on: it sent one now or before.
  var appNotifies: Bool { count > 0 || Self.notifying.withLock { $0.contains(bundleId) } }

  // Waits until `deadline`, or less when a notification arrives.
  func wait(until deadline: Date) {
    let seconds = deadline.timeIntervalSinceNow
    if seconds > 0 { _ = CFRunLoopRunInMode(mode, seconds, true) }
  }
}

// Element numbers and last reads are kept by pid. A pid that now runs another process than the one they came from
// would hand them on to it, so they are given up the first time a request serves the new process. Called under the
// app's lock, after the check that the process is the one the request was decided for.
func serve(_ app: AppIdentity, in session: AgentSession) {
  guard let start = app.processStart else { return }
  let replaced = session.lock.withLock { () -> Bool in
    let previous = session.servedProcesses.updateValue(start, forKey: app.pid)
    guard let previous, previous != start else { return false }
    session.lastReads[app.pid] = nil
    session.writtenFields[app.pid] = nil
    session.actedWindows[app.pid] = nil
    return true
  }
  if replaced { session.table.forget(numbersFrom: 0, pid: app.pid, keeping: []) }
}

func remember(_ read: LastRead, pid: pid_t, session: AgentSession) {
  session.lock.withLock {
    if session.lastReads.count >= maxRememberedReads, session.lastReads[pid] == nil { session.lastReads.removeAll() }
    session.lastReads[pid] = read
  }
}

// A read of the place last read in this session answers with what changed, unless the agent asks for everything.
// The full tree comes back on a first read, after a partial one, and when the changes would be longer than it.
func windowState(app: AppIdentity, params: JSON, session: AgentSession) throws -> JSON {
  var reply = try treeState(app: app, params: params, session: session)
  // A screenshot of the same window right after the tree, for what the tree cannot show. Without Screen Recording
  // the tree still comes back.
  if params["screenshot"] as? Bool == true, params["menu_bar"] as? Bool != true, params["menu_extras"] as? Bool != true {
    do {
      // The window the tree came from, also when it was a subtree.
      let root = try (params["root"] as? Int).map { try session.table.element($0, pid: app.pid) }
      let window = try root.flatMap { elementAttribute($0, kAXWindowAttribute) }
        ?? selectWindow(try applicationElement(app), params: params)
      reply.merge(try captureWindow(app: app, window: window)) { current, _ in current }
    } catch let error as HelperError {
      reply["screenshot_error"] = "\(error.code): \(error.message)"
    }
  }
  return reply
}

private let maxQueryLines = 60
let oldTreeNote = "[This may be old or only the frame of the window: the app tells nothing new while its window is in the Dock, on another Space or hidden. set_window with state shown brings a hidden app back, behind the user's windows.]"

// Only the lines that hold the text, from as deep a read as needed. It is no read of the window for later reports.
private func matchingLines(_ query: String, app: AppIdentity, params: JSON, session: AgentSession) throws -> JSON {
  let mintedFrom = session.table.nextFreeNumber
  var shown = Set<Int>()
  defer { session.table.forget(numbersFrom: mintedFrom, pid: app.pid, keeping: shown) }
  let wanted = plain(query)
  func look(allRows: Bool) throws -> (read: WindowRead, found: [String]) {
    var read = try readTree(app: app, params: params, session: session, shownToAgent: false, allRows: allRows)
    if read.tree.cutAtLimit, params["max_elements"] == nil {
      read = try readTree(app: app, params: params.merging(["max_elements": 5000]) { $1 }, session: session, shownToAgent: false, allRows: allRows)
    }
    return (read, read.tree.lines.filter { plain($0).contains(wanted) })
  }
  // Rows out of view can take many seconds, so they are read only when nothing else has the text.
  var (read, found) = try look(allRows: false)
  if found.isEmpty, !read.tree.shortLists.isEmpty { (read, found) = try look(allRows: true) }
  let lines = found.prefix(maxQueryLines)
  shown = Set(lines.compactMap(number(ofLine:)))
  session.table.acknowledge(read.tree.fingerprints.filter { shown.contains($0.key) })
  var text = [read.header] + (lines.isEmpty ? ["Nothing contains \"\(query)\"."] : lines.map { $0.trimmingCharacters(in: .whitespaces) })
  if found.count > lines.count { text.append("[\(found.count - lines.count) more]") }
  if !read.tree.shortLists.isEmpty { text.append("[Long lists were searched only in their rows in view; give a list as root to search all of it]") }
  if let reason = read.tree.partialReason { text.append("[Partial: \(reason)]") }
  if read.mayBeOld { text.append(oldTreeNote) }
  return ["tree": text.joined(separator: "\n")]
}

private func treeState(app: AppIdentity, params: JSON, session: AgentSession) throws -> JSON {
  if let query = params["query"] as? String, !plain(query).isEmpty { return try matchingLines(query, app: app, params: params, session: session) }
  let read = try readTree(app: app, params: params, session: session, shownToAgent: true)
  let previous = session.lock.withLock { session.lastReads[app.pid] }
  let isPartial = read.tree.partialReason != nil, age = read.mayBeOld ? "\n" + oldTreeNote : ""
  remember(LastRead(request: params, root: read.root, lines: read.tree.lines, isPartial: isPartial, cutAtLimit: read.tree.cutAtLimit), pid: app.pid, session: session)

  if params["full"] as? Bool != true, !isPartial, let previous, !previous.isPartial, !previous.reportedInPart,
     previous.covers(params, root: read.root) {
    switch treeDifference(before: previous.lines, after: read.tree.lines) {
    case .none:
      return ["tree": "\(read.header)\nNo change since your last read of this window. Pass full: true to see all of it.\(age)"] as JSON
    case .lines(let changes):
      let text = [read.header, "Changes since your last read of this window (+ new or changed, - gone); pass full: true to see all of it:"] + changes
      return ["tree": text.joined(separator: "\n") + age] as JSON
    case .whole:
      break
    }
  }
  let knowledge = knowledgeLines(forBundleId: app.bundleId)
  var text = ([read.header] + knowledge + read.tree.lines).joined(separator: "\n")
  if let reason = read.tree.partialReason { text += "\n[Partial: \(reason)]" }
  return ["tree": text + age] as JSON
}

enum TreeDifference: Equatable {
  case none
  // The lines added (+) and removed (-), shorter than the whole tree.
  case lines([String])
  // Only the whole tree tells what changed: the changes are as long as it, or the same lines came in another order.
  case whole
}

// How a read differs from the last read of the same place, line by line with their numbers.
func treeDifference(before: [String], after: [String]) -> TreeDifference {
  if before == after { return .none }
  let beforeSet = Set(before)
  let afterSet = Set(after)
  let added = after.filter { !beforeSet.contains($0) }
  let removed = before.filter { !afterSet.contains($0) }
  if added.isEmpty, removed.isEmpty { return .whole }
  guard added.count + removed.count < after.count, !linesReordered(before: before, after: after) else { return .whole }
  return .lines(added.map { "+ \($0)" } + removed.map { "- \($0)" })
}

// A busy indicator that was not there before the action means the app is still working on it. Both sides are the
// lines without their numbers, so one that only got a new number is not new.
private func showsNewBusyIndicator(_ lines: [String], comparedTo before: Set<String>) -> Bool {
  lines.contains { line in
    guard !before.contains(line) else { return false }
    return line.contains(" BusyIndicator") || (line.contains(" ProgressIndicator") && !line.contains(" value=\""))
  }
}

// What an app showed before an action, and whether the agent itself has seen it.
struct Baseline {
  let read: LastRead
  let isAgents: Bool
  // Nil when the app did not say, which is no evidence of a window that came or went.
  let windows: String?
}

// The agent's last read when it is recent and complete, so the report tells everything new to the agent; otherwise
// `given`, a read made while looking for the target, or a new one of the window acted in. Nil when the app cannot be read.
func baseline(app: AppIdentity, params: JSON, session: AgentSession, given: LastRead? = nil) -> Baseline? {
  let application = AXUIElementCreateApplication(app.pid)
  let titles = shownWindows(of: application)
  if let last = session.lock.withLock({ session.lastReads[app.pid] }), !last.isPartial, Date().timeIntervalSince(last.at) < baselineSeconds,
     isWhereItActs(last, app: app, params: params, session: session, given: given) {
    return Baseline(read: last, isAgents: true, windows: titles)
  }
  if let given, !given.isPartial || given.cutAtLimit { return Baseline(read: given, isAgents: false, windows: titles) }
  var place = params.filter { ["window", "menu_bar", "menu_extras"].contains($0.key) }
  // An element's own window, which need not be the first.
  for key in ["element", "from_element"] {
    // An element that is gone fails in the action itself.
    guard let number = params[key] as? Int, let element = try? session.table.element(number, pid: app.pid) else { continue }
    if MenuBarItems.holds(element, pid: app.pid) {
      place["menu_extras"] = true
    } else if let window = elementAttribute(element, kAXWindowAttribute) {
      place["window"] = windows(of: application).firstIndex { CFEqual($0, window) }
    }
  }
  let mintedFrom = session.table.nextFreeNumber
  defer { session.table.forget(numbersFrom: mintedFrom, pid: app.pid, keeping: []) }
  // An app without a window, or one too slow to read, only goes without a report of the change.
  guard let read = try? readTree(app: app, params: place, session: session, shownToAgent: false, seconds: baselineReadSeconds, includeHeader: false),
        read.tree.partialReason == nil || read.tree.cutAtLimit else { return nil }
  return Baseline(read: LastRead(request: place, root: read.root, lines: read.tree.lines, isPartial: read.tree.cutAtLimit, cutAtLimit: read.tree.cutAtLimit),
                  isAgents: false, windows: titles)
}

// Whether a read shows the window the action is in: a read of another one would show no change. An action that names no
// place, such as a menu command, can change any of them.
private func isWhereItActs(_ last: LastRead, app: AppIdentity, params: JSON, session: AgentSession, given: LastRead?) -> Bool {
  func window(of element: AXUIElement?) -> AXUIElement? {
    element.flatMap { stringAttribute($0, kAXRoleAttribute) == kAXWindowRole ? $0 : elementAttribute($0, kAXWindowAttribute) }
  }
  let acted: AXUIElement?
  // try?: an element that is gone fails in the action itself.
  if let number = params["element"] as? Int, let element = try? session.table.element(number, pid: app.pid), MenuBarItems.holds(element, pid: app.pid) {
    return last.request["menu_extras"] as? Bool == true
  }
  if let given {
    acted = window(of: given.root)
  } else if let number = params["element"] as? Int ?? params["from_element"] as? Int {
    // try?: an element that is gone fails in the action itself.
    acted = window(of: try? session.table.element(number, pid: app.pid))
  } else if params["window"] != nil || params["x"] != nil {
    // try?: so does a window that is gone.
    acted = try? selectWindow(AXUIElementCreateApplication(app.pid), params: params)
  } else {
    return true
  }
  guard let acted else { return true }
  return window(of: last.root).map { CFEqual($0, acted) } ?? false
}

// Runs an action, then reports what changed, so the agent sees the effect and no action claims a success it did not
// observe. After the first change it waits until the app stays the same for a moment, so a spinner or a half-drawn
// view is not reported as the result.
func acting(app: AppIdentity, session: AgentSession, before: Baseline?, _ action: (inout AXUIElement?) throws -> JSON) throws -> JSON {
  let view = UsersView.now()
  let watch = ChangeWatch(app: app)
  return try view.keptClear(of: { app.pid }) {
    var link: AXUIElement?
    var result = try action(&link)
    if view.restore(from: app.pid) { result["focus_returned"] = true }
    return try actionReport(result, state: observeChange(app: app, session: session, watch: watch, before: before, didNothing: result["delivery"] as? String == "unchanged", link: link))
  }
}

// What a press alone explains when it changes: the element pressed and the app's windows and sheets, as they were before.
struct PressEvidence {
  private let app: AXUIElement
  private let element: AXUIElement
  private let windows: [(window: AXUIElement, hasSheet: Bool)]?
  private let look: Look

  enum Look: Equatable {
    case shows([String?]), gone
    // The app did not say.
    case unknown
  }

  init?(_ prepared: PreparedAction, app: AppIdentity, session: AgentSession) {
    // try?: an element that is gone fails the press itself.
    guard prepared.tool == "press", let number = prepared.params["element"] as? Int, let element = try? session.table.element(number, pid: app.pid) else { return nil }
    (self.app, self.element) = (AXUIElementCreateApplication(app.pid), element)
    windows = Self.windows(of: self.app)
    look = Self.look(at: element)
  }

  func showsEffect(waiting seconds: TimeInterval) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    repeat {
      if Self.differs(from: look, now: Self.look(at: element)) { return true }
      if let windows, let now = Self.windows(of: app), !now.elementsEqual(windows, by: { $0.hasSheet == $1.hasSheet && CFEqual($0.window, $1.window) }) { return true }
      sleep(seconds: pollSeconds)
    } while Date() < end
    return false
  }

  static func differs(from before: Look, now: Look) -> Bool { before != .unknown && now != .unknown && before != now }

  // By what they are, in an order of their own: a title can change by itself, such as one that counts a download.
  private static func windows(of app: AXUIElement) -> [(window: AXUIElement, hasSheet: Bool)]? {
    guard !isScreenLocked(), let list = windowList(of: app) else { return nil }
    return list.map { ($0, hasModal($0)) }.sorted { CFHash($0.0) < CFHash($1.0) }
  }

  private static let evidenceAttributes = [kAXRoleAttribute, kAXTitleAttribute, kAXValueAttribute, kAXSelectedAttribute]

  private static func look(at element: AXUIElement) -> Look {
    let attrs = ElementAttributes(of: element, names: evidenceAttributes)
    guard !attrs.appStoppedAnswering else { return .unknown }
    var says: [String?] = []
    says.reserveCapacity(evidenceAttributes.count)
    for name in evidenceAttributes {
      switch attrs.read(name) ?? .absent {
      case .value(let value): says.append(describeValue(value))
      case .absent: says.append(nil)
      case .unreadable(.invalidUIElement): return .gone
      case .unreadable: return .unknown
      }
    }
    return .shows(says)
  }
}

func actionReport(_ delivery: JSON, state: JSON) throws -> JSON {
  var result = delivery
  // The change in `state` is the evidence then, and a false beside it only makes the agent look again. A value that was
  // read back and is not the one given stays false, whatever else changed, and so does what the action itself doubts in a note.
  let differs = result["value"] != nil
  if state["changed"] as? Bool == true, result["verified"] as? Bool == false, !differs, result["note"] == nil { result["verified"] = nil }
  if differs, result["verified"] as? Bool == false { result["note"] = "The element shows another value than the one given." }
  if result["verified"] as? Bool == false, result["note"] == nil, state["changed"] as? Bool != true, state["settled"] as? Bool != false {
    if result["delivery"] as? String == "pointer_event" {
      result["note"] = "The pointer event was posted, but no effect was seen. Check the window with screenshot before retrying. Custom views can change without reporting it or ignore input while inactive."
    } else {
      // Told plainly, since an agent unsure whether its press arrived reads the window again and again.
      result["note"] = result["delivery"] as? String == "accessibility" && state["changed"] as? Bool == false
        ? "The app took this once, and the window, read again since, is the same. Its effect may show elsewhere or not at all. Do not repeat it only to see a change."
        : "No effect was confirmed. Check the intended result before repeating the action."
    }
  }
  // Only a change seen in what was read before settles an error the app answered with. Without one the action may
  // have worked elsewhere, or later, or not at all, also when no change could be read.
  if let appError = result[appErrorKey] as? String, state["changed"] as? Bool != true {
    let seen = state["changed"] as? Bool == false
      ? "Nothing changed in what was read before the action"
      : "What changed could not be read (\(state["reason"] as? String ?? "no earlier read"))"
    throw HelperError(code: "outcome_unknown", message: "\(appError) \(seen), so it may or may not have worked. Read the state before trying again.")
  }
  result["state"] = state
  return result
}

// The checks a read of the app passed when the request began, made again for each read of a change report, which
// can go on for seconds after the action: the user may remove the app from the list, the app may quit, the screen
// may lock and the client may give up meanwhile. Nil while the app may still be read.
func observationRefusal(app: AppIdentity, session: AgentSession, request: JSON) -> String? {
  // The action has run, so a stop says only that the report ended, never that the request did nothing.
  if let stop = currentConnection()?.stopCause {
    return "\(stop.code): the request was \(stop.code == "expired" ? "out of time" : "cancelled") while its effect was being read"
  }
  do {
    try AccessGate.require(app, session: session)
    try requireSameProcess(app)
    try requireScreenUnlocked("get_window_state", params: request, app: app, session: session, byPicture: false)
    return nil
  } catch let error as HelperError {
    return "\(error.code): \(error.message)"
  } catch {
    return error.localizedDescription
  }
}

// The lines of two reads of which at least one ends at its element limit. What an insertion pushed past the limit, or a
// removal pulled in, shows as a run of unmatched lines at the end of one of them; that run says nothing about a change.
func trimmingCutEnds(before: [String], after: [String]) -> (before: [String], after: [String]) {
  let old = content(of: before), new = content(of: after)
  let shared = Set(old).intersection(new)
  func trimmed(_ lines: [String], _ text: [String]) -> [String] {
    guard let last = text.lastIndex(where: shared.contains), last + 1 < lines.count else { return lines }
    return Array(lines[...last])
  }
  return (trimmed(before, old), trimmed(after, new))
}

// `watch` was made before the action, so it holds what the app reported while the action ran.
// `didNothing` when the value asked for was there already, so there is nothing to wait for. `latest` is what the last
// action of a plan found: the wait is for that one's effect, which an earlier action's must not stand in for, and a plan
// can end with everything as it was before.
func observeChange(
  app: AppIdentity, session: AgentSession, watch: ChangeWatch?, before baseline: Baseline?,
  didNothing: Bool = false, latest: LastRead? = nil, link: AXUIElement? = nil,
  checkRefusal: (AppIdentity, AgentSession, JSON) -> String? = observationRefusal,
  readWindow: (AppIdentity, JSON, AgentSession, TimeInterval) throws -> WindowRead = { app, params, session, seconds in
    try readTree(app: app, params: params, session: session, shownToAgent: false, seconds: seconds, includeHeader: false)
  },
  readWindows: (pid_t) -> String? = { shownWindows(of: AXUIElementCreateApplication($0)) }
) -> JSON {
  guard let baseline else {
    return ["unknown": true, "reason": "The app could not be read before this action, so changes cannot be reported."] as JSON
  }
  let last = baseline.read
  let started = Date()
  // The reads below number new elements the agent never sees. Those numbers the reported read does not hold are
  // given up at the end, so they do not push out numbers the agent holds.
  let mintedFrom = session.table.nextFreeNumber
  var shownNumbers = Set<Int>()
  defer { session.table.forget(numbersFrom: mintedFrom, pid: app.pid, keeping: shownNumbers) }
  let initialContent = content(of: last.lines)
  let before = Set(initialContent)
  let start = latest.flatMap { !$0.isPartial && $0.covers(last.request, root: last.root) ? $0.lines : nil }
  var after = start ?? last.lines
  var afterContent = start.map(content(of:)) ?? initialContent
  var afterRoot = last.root, isOld = false
  var afterCut = last.cutAtLimit
  var completeReads = 0
  var afterFingerprints: [Int: [String?]] = [:]
  var linkNodes: [TreeNode] = []
  var lastChange: Date?
  var settled = true
  var lastRead = started
  var noticesAtRead = 0
  while true {
    let followsNotices = watch?.appNotifies == true
    if didNothing {
      // One read, for what else is new to the agent.
    } else if let watch, followsNotices {
      // The next read: once notifications pause, or after a quiet stretch that confirms or ends the wait.
      while true {
        let pending = watch.count != noticesAtRead
        let next = pending
          ? min(watch.lastAt.addingTimeInterval(noticePauseSeconds), lastRead.addingTimeInterval(readEverySeconds))
          : lastRead.addingTimeInterval(lastChange == nil ? silentSeconds : confirmSeconds)
        let due = min(next, started.addingTimeInterval(settleLimitSeconds))
        if Date() >= due { break }
        watch.wait(until: due)
      }
    } else if let watch {
      // Still delivers notifications, which show whether this app sends them.
      let due = Date().addingTimeInterval(pollSeconds)
      while Date() < due { watch.wait(until: due) }
    } else {
      sleep(seconds: pollSeconds)
    }
    noticesAtRead = watch?.count ?? 0
    // Nothing read before a refusal is reported either.
    if let refusal = checkRefusal(app, session, last.request) {
      return ["unknown": true, "reason": "Changes cannot be reported: \(refusal)"] as JSON
    }
    // What a read shows is as old as its start, and reading a large window takes a while.
    let now = Date()
    let read: WindowRead
    do {
      read = try readWindow(app, last.request, session, min(pollReadSeconds, max(settleLimitSeconds - now.timeIntervalSince(started), pollSeconds)))
    } catch {
      // The last window closing, or the part read before going away, is itself what changed.
      if let now = readWindows(app.pid), let before = baseline.windows, now != before,
         (error as? HelperError)?.code == "window_not_found" { return ["changed": true, "windows": now] as JSON }
      let reason = (error as? HelperError)?.message ?? error.localizedDescription
      return ["unknown": true, "reason": "What was read before cannot be read again: \(reason)"] as JSON
    }
    if let partial = read.tree.partialReason, !read.tree.cutAtLimit {
      // A read cut short at the end of the wait leaves the last complete one to report.
      guard completeReads > 0 else { return ["unknown": true, "reason": "The app answered only in part: \(partial)"] as JSON }
      settled = false
      break
    }
    completeReads += 1
    lastRead = now
    // Some apps, such as System Settings, hand out new elements for unchanged ones on every read, which renumbers
    // them; only a change in what the lines say counts as the app still changing.
    if read.tree.lines != after {
      let readContent = content(of: read.tree.lines)
      if readContent != afterContent || numberedLinesMoved(before: after, after: read.tree.lines) { lastChange = now }
      after = read.tree.lines
      afterContent = readContent
    }
    (afterRoot, isOld) = (read.root, read.mayBeOld)
    afterCut = read.tree.cutAtLimit
    afterFingerprints = read.tree.fingerprints
    if link != nil { linkNodes = read.tree.nodes }
    // An unchanged delivery needs only one complete read, even if unrelated UI changed meanwhile.
    if didNothing { break }
    let waited = now.timeIntervalSince(started)
    guard let changedAt = lastChange else {
      if waited >= firstChangeSeconds { break }
      continue
    }
    let quiet = followsNotices ? confirmSeconds : quietSeconds
    if now.timeIntervalSince(changedAt) >= quiet, !showsNewBusyIndicator(afterContent, comparedTo: before) { break }
    if waited >= settleLimitSeconds {
      settled = false
      break
    }
  }
  // Asks the browser too, so it comes before the last check and before anything counts as shown.
  let loading = link != nil && settled && browserShowsStop(in: linkNodes)
  // The reads may have taken seconds; what they saw is shown only if the app may still be read now.
  if let refusal = checkRefusal(app, session, last.request) {
    return ["unknown": true, "reason": "Changes cannot be reported: \(refusal)"] as JSON
  }
  let report = stateReport(baseline, after: after, sameRoot: sameElement(last.root, afterRoot), cut: afterCut,
                           windows: readWindows(app.pid))
  var state = report.state
  if isOld, state["changed"] as? Bool == false {
    return ["unknown": true, "reason": "The app tells nothing new while its window is in the Dock, on another Space or hidden"] as JSON
  }
  // The agent's own read stays complete with this report, so every number it holds stays; of a read made only for the
  // report, the numbers in the lines shown.
  let shown = Set(report.shown.compactMap(number(ofLine:)))
  shownNumbers = baseline.isAgents ? Set(after.compactMap(number(ofLine:))) : shown
  // Only the lines the report shows count as seen.
  session.table.acknowledge(afterFingerprints.filter { shown.contains($0.key) })
  if !settled {
    state["settled"] = false
    state["note"] = "The app was still changing or showed a busy indicator after \(Int(settleLimitSeconds)) s. Read the state again before relying on it."
  }
  if let link, settled {
    reportNavigation(in: &state, loading: loading, linkStillShown: linkNodes.contains { CFEqual(link, $0.element) })
  }
  if baseline.isAgents {
    remember(LastRead(request: last.request, root: afterRoot, lines: after, isPartial: afterCut, cutAtLimit: afterCut,
                      reportedInPart: last.reportedInPart || report.inPart), pid: app.pid, session: session)
  }
  return state
}

private func sameElement(_ first: AXUIElement?, _ second: AXUIElement?) -> Bool {
  guard let first, let second else { return first == nil && second == nil }
  return CFEqual(first, second)
}

// An element that only says something else now is told once, by its new line, under `updated`. The buttons in a window's
// title bar come and go with sheets and the pointer, which says nothing about what the app did.
func compact(_ state: JSON) -> JSON {
  var state = state
  let isContent = { (line: String) in !titleBarButtons.contains { line.contains($0) } }
  let added = (state["added"] as? [String] ?? []).filter(isContent), removed = (state["removed"] as? [String] ?? []).filter(isContent)
  let before = Set(removed.compactMap(number(ofLine:))), after = Set(added.compactMap(number(ofLine:)))
  let lines = [
    "updated": added.filter { number(ofLine: $0).map(before.contains) ?? false },
    "added": added.filter { !(number(ofLine: $0).map(before.contains) ?? false) },
    "removed": removed.filter { !(number(ofLine: $0).map(after.contains) ?? false) },
  ]
  for (key, list) in lines { state[key] = list.isEmpty ? nil : list }
  if lines.values.allSatisfy(\.isEmpty), state["reordered"] == nil, state["more_changes"] == nil { state["changed"] = false }
  return state
}

private let titleBarButtons = ["Button(CloseButton)", "Button(MinimizeButton)", "Button(ZoomButton)", "Button(FullScreenButton)"]

struct StateReport {
  var state: JSON
  // The lines the agent sees in it, and whether it leaves out some.
  let shown: [String]
  let inPart: Bool
}

// What the agent is told about the app after an action: what changed where it was read, or the window now in its place,
// and the app's windows when they are others than before.
func stateReport(_ baseline: Baseline, after: [String], sameRoot: Bool, cut: Bool, windows: String?) -> StateReport {
  let last = baseline.read
  var state: JSON
  var shown: [String]
  var inPart: Bool
  if !sameRoot, last.request["root"] == nil, Set(content(of: last.lines)).intersection(content(of: after)).count * 2 < after.count {
    // Another window is in front now: what it holds, rather than two windows compared.
    shown = Array(after.prefix(maxNewWindowLines))
    inPart = after.count > shown.count || cut
    state = ["changed": true, "new_window": shown]
    if inPart { state["more"] = true }
  } else {
    let bounded = cut || last.cutAtLimit
    let sides = bounded && last.lines != after ? trimmingCutEnds(before: last.lines, after: after) : (before: last.lines, after: after)
    state = changeReport(before: sides.before, after: sides.after)
    if bounded { state["note"] = "Only the first \(defaultMaxElements) elements were compared." }
    shown = (state["added"] as? [String] ?? []) + (state["renumbered"] as? [String] ?? [])
    inPart = bounded || state["more_changes"] != nil || state["more_renumbered"] != nil || state["reordered"] != nil
    // The numbers to use now matter only to an agent that holds the old ones.
    if !baseline.isAgents { (state["renumbered"], state["more_renumbered"]) = (nil, nil) }
    state = compact(state)
  }
  if let windows, let before = baseline.windows, windows != before {
    state["windows"] = windows
    state["changed"] = true
  }
  return StateReport(state: state, shown: shown, inPart: inPart)
}
