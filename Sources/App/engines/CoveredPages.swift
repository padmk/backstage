// Pages of Chromium in windows that others cover whole. Chromium stops drawing there, and with it telling Accessibility
// what changed: a page that was read before shows nothing new until something asks it, and one that was not read yet has
// no tree at all. One point of the window in view is enough for it to build the tree, within about 50 ms (Electron 44,
// macOS 27.3.1).

import AppKit
import ApplicationServices
import Synchronization

// How long a window that shows takes at most to build its page.
private let pageShowsSeconds = 0.8
// One that was asked for its page while it was hidden takes longer once it shows.
let pageAfterHidingSeconds = 2.0
private let pagePollSeconds = 0.02
private let windowArrivesSeconds = 0.1
// While a screen reader is there, macOS slides a window to its new place for a quarter of a second (27.3.1).
let slideSeconds = 0.5
// A page answered 10 to 20 ms after it was asked.
private let pageAnswersSeconds = 0.04
// A page drew what had changed within this time of its window showing.
private let pageDrawsSeconds = 0.15
// Less than this of a window's edge may lie under a rounded corner.
private let leastExposed: CGFloat = 40

// When each window was last moved to get its page, so one that never builds any is not moved at every look. A page that
// crashed or was loaded again gets another try.
private let triedWindows = Mutex<[CGWindowID: Double]>([:])
private let tryAgainSeconds = 60.0

private func wasTried(_ number: CGWindowID) -> Bool {
  let now = ProcessInfo.processInfo.systemUptime
  return triedWindows.withLock { tried in
    tried = tried.filter { now - $0.value < tryAgainSeconds }
    return tried[number] != nil
  }
}

// Windows that had no page while nobody could see them, and when that was last so. Until the page comes, what they tell is only
// the frame. After that time one without a page is taken for a window that has none.
private let framesOnly = Mutex<[CGWindowID: Double]>([:])

func noteFrameOnly(_ number: CGWindowID, at now: Double = ProcessInfo.processInfo.systemUptime) { framesOnly.withLock { $0[number] = now } }

func clearFrameOnly(_ number: CGWindowID) { framesOnly.withLock { $0[number] = nil } }

enum FrameOnly { case never, lately, longAgo }

// One noted long ago still gets its time to build the page once it shows, so only that ends the note, never its age.
func frameOnly(_ number: CGWindowID, at now: Double = ProcessInfo.processInfo.systemUptime) -> FrameOnly {
  framesOnly.withLock { $0[number].map { now - $0 < tryAgainSeconds ? .lately : .longAgo } ?? .never }
}

private func noteTry(_ number: CGWindowID) {
  let now = ProcessInfo.processInfo.systemUptime
  triedWindows.withLock { tried in
    tried = tried.filter { now - $0.value < tryAgainSeconds }
    tried[number] = now
  }
}

private func forgetTry(_ number: CGWindowID) { triedWindows.withLock { $0[number] = nil } }

// Before a window of Chromium is read: nothing for one that shows; a covered one is made to tell what changed, or to build
// its page when it has none. False where that cannot be done, so what it tells may be old.
@discardableResult
func bringPageUpToDate(in window: AXUIElement, of application: AXUIElement, app: AppIdentity, until deadline: Date, allowRecovery: Bool = true) -> Bool {
  let limit = cappedDeadline(deadline)
  guard !isScreenLocked(), let number = windowNumber(of: window), let box = frame(of: window), !PeekingWindow.isOut(app) else { return true }
  guard Date() < limit, currentConnection()?.stopCause == nil else { return false }
  let order = WindowOrder.now().windows, screens = displays().map(\.frame)
  guard let index = order.firstIndex(where: { $0.number == number }) else {
    // Without its page there is only the frame of the window to tell of.
    switch askUnseenPage(in: window, until: limit) {
    case .found:
      clearFrameOnly(number)
      return true
    case .absent:
      noteFrameOnly(number)
      return false
    case .inconclusive:
      return false
    }
  }
  let above = order[..<index].map(\.bounds)
  guard isCovered(box, by: above, on: screens) else {
    let noted = frameOnly(number)
    if noted == .never { return true }
    let isThere = waitForPage(in: window, number: number, until: limit, allowWait: allowRecovery)
    // One that had its time and still has none is taken for a window without a page.
    let isKnown = isThere || noted == .longAgo && wasTried(number)
    if isKnown { clearFrameOnly(number) }
    return isKnown
  }
  let searchLimit = min(limit, Date().addingTimeInterval(pageSearchSeconds))
  switch findPageArea(in: window, until: searchLimit) {
  case .found:
    clearFrameOnly(number)
    // The browser passes the question on to the page, which first brings itself up to date to answer it. It changes nothing.
    var element: AXUIElement?
    AXUIElementCopyElementAtPosition(application, Float(box.midX), Float(box.midY), &element)
    sleep(seconds: pageAnswersSeconds, until: limit)
    return true
  case .inconclusive:
    return false
  case .absent:
    break
  }
  guard !wasTried(number) else { return frameOnly(number) != .lately }
  // Moved only when the page then has the time to come: a move for less would be made again at the next look.
  if allowRecovery, limit.timeIntervalSinceNow >= pageShowsSeconds, currentConnection()?.stopCause == nil,
     let place = edgePlace(for: window, box: box, behind: above, on: screens) {
    noteTry(number)
    if showEdge(of: window, number: number, app: app, at: place, returningTo: box.origin, until: limit) {
      clearFrameOnly(number)
      // Only a try without a page rules out another: this one may be loaded again or crash.
      forgetTry(number)
      return true
    }
  }
  noteFrameOnly(number)
  return false
}

// Where the window shows its edge, on its own display, since macOS puts a window that comes to another one on top there.
private func edgePlace(for window: AXUIElement, box: CGRect, behind above: [CGRect], on screens: [CGRect]) -> CGPoint? {
  guard let screen = screens.first(where: { $0.contains(CGPoint(x: box.midX, y: box.midY)) }), !boolAttribute(window, "AXFullScreen"), isSettable(window, kAXPositionAttribute) else { return nil }
  return peekPlace(for: box, behind: above, on: screen, among: screens) ?? cornerPeekPlace(for: box.size, on: screen, among: screens)
}

private let qtLooks = 4

// Before a picture is taken: a window of Chromium, Flutter or Qt that cannot be seen still holds what it drew last. A
// covered one shows its edge until the request ends, so it draws again; Qt draws there anyway (6.12, macOS 27.3.1). False
// where that cannot be done, so the picture may be old.
func bringPictureUpToDate(of window: AXUIElement, app: AppIdentity) -> Bool {
  // A program that loads Qt itself, such as one in Python, shows it only by its elements; the window does not say it.
  let isQt = interfaces(path: app.path).contains(.qt) || (attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(qtLooks).contains { isQtElement($0) }
  guard isQt || isFlutterApp(path: app.path) || isChromiumApp(path: app.path), !isScreenLocked(), let number = windowNumber(of: window), let box = frame(of: window) else { return true }
  if PeekingWindow.isOut(app) { return PeekingWindow.isOut(number) }
  let order = WindowOrder.now().windows, screens = displays().map(\.frame)
  guard let index = order.firstIndex(where: { $0.number == number }) else { return false }
  let above = order[..<index].map(\.bounds)
  guard !isQt, isCovered(box, by: above, on: screens) else { return true }
  guard let place = edgePlace(for: window, box: box, behind: above, on: screens),
        PeekingWindow.show(window, number: number, app: app, at: place, home: box, behind: above, on: screens) else { return false }
  return true
}

// While a change is awaited in a page: one that nobody sees tells it only when it is asked.
func askForChanges(around element: AXUIElement, app: AppIdentity, until deadline: Date? = nil) {
  guard isChromiumApp(path: app.path), let window = elementAttribute(element, kAXWindowAttribute) else { return }
  let limit = cappedDeadline(deadline ?? Date().addingTimeInterval(pageAfterHidingSeconds))
  bringPageUpToDate(in: window, of: AXUIElementCreateApplication(app.pid), app: app, until: limit, allowRecovery: deadline == nil)
}

// Until the page tells it. What it says without being asked can be a step behind, so it is asked before every look but the first.
func waitAsking(around element: AXUIElement, app: AppIdentity, seconds: TimeInterval, until isSo: () -> Bool) -> Bool {
  waitAsking(around: element, app: app, seconds: seconds) { _ in isSo() }
}

func waitAsking(around element: AXUIElement, app: AppIdentity, seconds: TimeInterval, until isSo: (Date) -> Bool) -> Bool {
  let deadline = cappedDeadline(Date().addingTimeInterval(seconds))
  while !isSo(deadline) {
    guard Date() < deadline, currentConnection()?.stopCause == nil else { return false }
    let beforeAsk = Date()
    askForChanges(around: element, app: app, until: deadline)
    let remainingPoll = 0.01 - Date().timeIntervalSince(beforeAsk)
    if remainingPoll > 0 { sleep(seconds: remainingPoll, until: deadline) }
  }
  return true
}

// In the Dock or on another Space a question about a point does not reach the page. One to show itself does, within 10 ms,
// and scrolls nothing, since it is about the page as a whole (Electron 44, macOS 27.3.1).
private func askUnseenPage(in window: AXUIElement, until deadline: Date) -> PageLookup {
  let searchLimit = min(deadline, Date().addingTimeInterval(pageSearchSeconds))
  let lookup = findPageArea(in: window, until: searchLimit)
  guard case .found(let page) = lookup else { return lookup }
  AXUIElementPerformAction(page, "AXScrollToVisible" as CFString)
  sleep(seconds: pageAnswersSeconds, until: deadline)
  return .found(page)
}

// Looks for the page until it is there or the time is up. `hadItsTime` is false when the caller had clearly less time than
// a page may take or the request was stopped, which says nothing about whether the window has one. A look that the end of
// the time cuts short is no such case.
func pageComes(within seconds: TimeInterval, until deadline: Date, look: (Date) -> PageLookup) -> (isThere: Bool, hadItsTime: Bool) {
  let started = Date(), limit = min(started.addingTimeInterval(seconds), deadline)
  while Date() < limit, currentConnection()?.stopCause == nil {
    if case .found = look(limit) { return (true, true) }
    sleep(seconds: pagePollSeconds, until: limit)
  }
  return (false, currentConnection()?.stopCause == nil && Date().timeIntervalSince(started) >= seconds * 0.9)
}

// One that was hidden before anybody read it builds its page only now that it shows. Others without a page, such as the bars
// of a browser in full screen, never have one.
private func waitForPage(in window: AXUIElement, number: CGWindowID, until deadline: Date, allowWait: Bool) -> Bool {
  guard allowWait, !wasTried(number) else { return hasPage(window, until: min(deadline, Date().addingTimeInterval(pageSearchSeconds))) }
  let page = pageComes(within: pageAfterHidingSeconds, until: deadline) { findPageArea(in: window, until: $0) }
  // A caller in a hurry has not tried it for long enough.
  if !page.isThere, page.hadItsTime { noteTry(number) }
  return page.isThere
}

// Lets the window show one point of its edge beside one that covers it, until its page is there, and tells whether it is.
// Not through the effect gate: it is back in its place before the read, also after a stop.
private func showEdge(of window: AXUIElement, number: CGWindowID, app: AppIdentity, at place: CGPoint, returningTo origin: CGPoint, until deadline: Date) -> Bool {
  // What shows of it must not have the windows over it raised.
  UsersView.whileForward(app.pid) {
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue(place))
    // macOS may choose another place than the one asked for.
    let moved = waitUntilArrived(number, at: place, until: deadline)
    defer { UsersView.putBack(window, number: number, at: origin, from: [place] + [moved].compactMap { $0 }) }
    return pageComes(within: pageShowsSeconds, until: deadline) { findPageArea(in: window, until: $0) }.isThere
  }
}

// Neither Chromium nor Flutter draws in a window that others cover whole, so for a picture it shows its edge for as long as a request,
// a plan or a wait works in it, and goes home then. Clicks reach it there too, since they are sent to the window.
enum PeekingWindow {
  private struct Peek {
    let pid: pid_t
    let window: Exclusive<AXUIElement>
    let number: CGWindowID
    let home: CGRect
    var places: [CGPoint]
    var isReturning = false
  }
  private struct State {
    var out: [String: Peek] = [:]
    // The waits that look at the app again and again, so the window does not come and go with every look.
    var waits: [String: Int] = [:]
  }
  private static let state = Mutex(State())

  // Another window of the app that shows is enough. One goes home at once when the user went to the app, or when nothing
  // covers its own place any more.
  static func isOut(_ app: AppIdentity) -> Bool {
    guard let out = state.withLock({ $0.out[app.bundleId] }), out.pid == app.pid else { return false }
    let order = WindowOrder.now().windows, above = order.prefix { $0.number != out.number }.map(\.bounds)
    if !isCovered(out.home, by: above, on: displays().map(\.frame)) || onMain({ NSRunningApplication(processIdentifier: app.pid)?.isActive }) == true { putBack(app.bundleId) }
    return state.withLock { $0.out[app.bundleId] != nil }
  }

  static func isOut(_ number: CGWindowID?) -> Bool { home(of: number) != nil }

  // Where a window that is out belongs. Everything that asks what covers what goes by that place.
  static func home(of number: CGWindowID?) -> CGPoint? { state.withLock { $0.out.values.first { $0.number == number }?.home.origin } }

  // False where the window went nowhere that shows it; it is home again then.
  @discardableResult
  fileprivate static func show(_ window: AXUIElement, number: CGWindowID, app: AppIdentity, at place: CGPoint, home box: CGRect,
                               behind above: [CGRect], on screens: [CGRect]) -> Bool {
    // Two copies of an app can run at once, and only one entry is kept for them.
    if state.withLock({ $0.out[app.bundleId].map { $0.pid != app.pid } }) == true { putBack(app.bundleId) }
    let known = Exclusive(window)
    // A quit waits until it is back.
    let isFirst = state.withLock { $0.out.updateValue(Peek(pid: app.pid, window: known, number: number, home: box, places: [place]), forKey: app.bundleId) == nil }
    if isFirst { RequestActivity.startedCleanup() }
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue(place))
    // macOS may have chosen another place.
    let other = waitUntilArrived(number, at: place)
    if let other, other != place { state.withLock { $0.out[app.bundleId]?.places.append(other) } }
    // Under a round corner a few points show, which the frames do not tell.
    guard let other, other == place || !isCovered(CGRect(origin: other, size: box.size), by: above, on: screens) else {
      noteTry(number)
      putBack(app.bundleId)
      return false
    }
    sleep(seconds: pageDrawsSeconds)
    return true
  }

  // As the app's lock is given up, so the next request finds the window at home.
  static func requestEnded(_ bundleId: String) {
    if state.withLock({ $0.waits[bundleId] == nil }) { putBack(bundleId) }
  }

  static func waiting<T>(for app: AppIdentity, connection: Connection, _ body: () throws -> T) rethrows -> T {
    state.withLock { $0.waits[app.bundleId, default: 0] += 1 }
    defer {
      let isLast = state.withLock { state in
        state.waits[app.bundleId] = state.waits[app.bundleId].flatMap { $0 > 1 ? $0 - 1 : nil }
        return state.waits[app.bundleId] == nil && state.out[app.bundleId] != nil
      }
      // try?: where another request holds the app, that one puts the window back.
      if isLast { try? AppLocks.with(app.bundleId, connection: connection) {} }
    }
    return try body()
  }

  static func putBack(_ bundleId: String) {
    // One caller at a time, so that each window is counted back once.
    let found = state.withLock { state -> Peek? in
      guard let peek = state.out[bundleId], !peek.isReturning else { return nil }
      state.out[bundleId]?.isReturning = true
      return peek
    }
    guard let peek = found else { return }
    peek.window.withLock { _ = UsersView.putBack($0, number: peek.number, at: peek.home.origin, from: peek.places) }
    waitUntilArrived(peek.number, at: peek.home.origin)
    state.withLock { $0.out[bundleId] = nil }
    RequestActivity.ended()
  }
}

// Until the window is there, or stands still elsewhere.
@discardableResult
private func waitUntilArrived(_ number: CGWindowID, at place: CGPoint, until limit: Date? = nil) -> CGPoint? {
  let deadline = min(Date().addingTimeInterval(slideSeconds), limit ?? .distantFuture)
  var last: CGPoint?, since = Date()
  while Date() < deadline, let now = windowOrigin(number) {
    if now == place { return now }
    if now != last { (last, since) = (now, Date()) }
    if Date().timeIntervalSince(since) > windowArrivesSeconds { return now }
    sleep(seconds: 0.005, until: deadline)
  }
  return windowOrigin(number) ?? last
}

// Whether nothing of the window can be seen.
func isCovered(_ box: CGRect, by above: [CGRect], on screens: [CGRect]) -> Bool {
  screens.allSatisfy { exposedArea(of: box.intersection($0), under: above) < 1 }
}

func isCoveredNow(_ window: AXUIElement) -> Bool {
  let order = WindowOrder.now().windows
  guard let number = windowNumber(of: window), let index = order.firstIndex(where: { $0.number == number }), let box = frame(of: window) else { return false }
  return isCovered(box, by: order[..<index].map(\.bounds), on: displays().map(\.frame))
}

// A place where the window sticks out by one point from behind one of those that cover it, and is covered otherwise. Not
// one that reaches onto another display, where it would lie on top. Of several the one the window slides to with the least to see,
// since the way there may lead over a gap between the user's windows.
func peekPlace(for home: CGRect, behind above: [CGRect], on screen: CGRect, among screens: [CGRect]) -> CGPoint? {
  let size = home.size
  let areas = above.map { $0.intersection(screen) }.filter { !$0.isNull }
  let places = areas.flatMap { cover -> [CGPoint] in
    // Along the edge, as far inside the cover as the window's size allows.
    let x = min(max(cover.midX - size.width / 2, cover.minX), max(cover.maxX - size.width, cover.minX))
    let y = min(max(cover.midY - size.height / 2, cover.minY), max(cover.maxY - size.height, cover.minY))
    return [CGPoint(x: cover.maxX + 1 - size.width, y: y), CGPoint(x: cover.minX - 1, y: y), CGPoint(x: x, y: cover.maxY + 1 - size.height)]
  }
  let maxExposed = size.width + size.height
  let shown = places.map { CGPoint(x: $0.x.rounded(), y: $0.y.rounded()) }.compactMap { place -> (place: CGPoint, area: CGFloat, onTheWay: CGFloat)? in
    let box = CGRect(origin: place, size: size)
    guard liesOnlyOn(screen, among: screens, box) else { return nil }
    let area = exposedArea(of: box.intersection(screen), under: areas)
    guard area >= leastExposed, area <= maxExposed else { return nil }
    return (place: place, area: area, onTheWay: exposedArea(of: box.union(home).intersection(screen), under: areas))
  }
  return shown.min { ($0.onTheWay, $0.area) < ($1.onTheWay, $1.area) }?.place
}

// Where the window lies under a bottom corner of its display. A window that fills the display leaves no edge free, but its
// corners are round, and the few points they let through are enough.
func cornerPeekPlace(for size: CGSize, on screen: CGRect, among screens: [CGRect]) -> CGPoint? {
  let y = (screen.maxY - size.height / 2).rounded()
  return [CGPoint(x: (screen.maxX - size.width / 2).rounded(), y: y), CGPoint(x: (screen.minX - size.width / 2).rounded(), y: y)].first {
    liesOnlyOn(screen, among: screens, CGRect(origin: $0, size: size))
  }
}

private func liesOnlyOn(_ screen: CGRect, among screens: [CGRect], _ box: CGRect) -> Bool { screens.allSatisfy { $0 == screen || !$0.intersects(box) } }

// How much of a rectangle none of the others covers.
func exposedArea(of box: CGRect, under above: [CGRect]) -> CGFloat {
  guard !box.isNull, !box.isEmpty else { return 0 }
  let covers = above.map { $0.intersection(box) }.filter { !$0.isNull && !$0.isEmpty }
  let xs = Set(covers.flatMap { [$0.minX, $0.maxX] } + [box.minX, box.maxX]).sorted()
  let ys = Set(covers.flatMap { [$0.minY, $0.maxY] } + [box.minY, box.maxY]).sorted()
  var area: CGFloat = 0
  for (left, right) in zip(xs, xs.dropFirst()) {
    for (top, bottom) in zip(ys, ys.dropFirst()) {
      let middle = CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
      if !covers.contains(where: { $0.contains(middle) }) { area += (right - left) * (bottom - top) }
    }
  }
  return area
}
