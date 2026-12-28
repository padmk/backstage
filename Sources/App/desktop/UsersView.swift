// What the user has in front of them while an agent works: the app with the focus, and the order of the windows. An app
// can bring its windows up by itself, as when it starts, opens a document or shows a dialog, also without taking the
// focus. The user's app then gets the focus back, and the windows they saw come up again. Nothing else is ever moved: no
// call lowers a window of another app, and raising the ones in front of it instead makes each flash up. What the user
// rearranges meanwhile stays as they left it.

import AppKit
import Synchronization

// About one frame of the display.
private let watchGapSeconds = 0.016
// A window that cannot be raised is not tried on and on, which would keep moving the others.
private let maxRaises = 20
// How long the order takes to show what was raised. Changes within it are taken for Backstage's own, any other for the
// user's.
private let ownMoveSeconds = 0.3
// An app that leaves the windows alone this long may have them raised over it as often again.
private let stillSeconds = 0.06
private let maxFinalPasses = 3
// How long one raised window is waited for before the next.
private let raiseShowSeconds = 0.06
private let putBackTries = 5
private let lateTries = 20
private let lateTrySeconds = 0.5
private let raisePollSeconds = 0.002
// An app that does not answer cannot be raised, and must not hold up the reply.
private let raiseTimeoutSeconds: Float = 0.5
private let showSeconds = 0.6
private let showSettleSeconds = 0.04
// The corners of a window are round and its shadow lies around it, so one behind it keeps this far from its edges.
private let coverMargin: CGFloat = 30
private let sheetRoom: CGFloat = 200

private let cornerPoints: CGFloat = 2

// Where a window of this size shows only a corner of itself on the display, and nothing on the others.
func cornerPlace(for size: CGSize, on display: CGRect, among screens: [CGRect]) -> CGPoint? {
  let y = display.maxY - cornerPoints
  return [CGPoint(x: display.maxX - cornerPoints, y: y), CGPoint(x: display.minX - size.width + cornerPoints, y: y)].first { place in
    screens.allSatisfy { $0 == display || !$0.intersects(CGRect(origin: place, size: size)) }
  }
}

// Where a window of this size lies wholly behind `cover`. Near its corner, since a window can grow as it is shown, and with some
// room beside it for a wider sheet.
func placeBehind(_ cover: CGRect, for size: CGSize) -> CGPoint? {
  let inner = cover.insetBy(dx: coverMargin, dy: coverMargin)
  let free = CGSize(width: inner.width - size.width, height: inner.height - size.height)
  guard free.width >= 0, free.height >= 0 else { return nil }
  return CGPoint(x: (inner.minX + min(free.width / 4, sheetRoom)).rounded(), y: (inner.minY + min(free.height / 4, sheetRoom)).rounded())
}
// An app that takes the focus again and again gets to keep it until the action ends.
private let maxFocusReturns = 5
// About half a second without the focus: what it takes after that is a new attempt.
private let focusSettledLooks = 30
// How long an app may take to come forward after the user's click or shortcut.
private let switchSeconds = 0.5
private let tabKey: CGKeyCode = 48

struct WindowOrder: Equatable {
  struct Window: Equatable {
    let number: CGWindowID
    let pid: pid_t
    let bounds: CGRect
  }

  // The ordinary windows on the screen, front to back.
  let windows: [Window]

  static func now() -> WindowOrder {
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return WindowOrder(windows: list.compactMap { info in
      guard info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
            let number = info[kCGWindowNumber as String] as? CGWindowID, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
            let box = info[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: box as CFDictionary)
      else { return nil }
      return Window(number: number, pid: pid, bounds: PeekingWindow.home(of: number).map { CGRect(origin: $0, size: bounds.size) } ?? bounds)
    })
  }

  // Whether the user would see the same with this window raised, as macOS does with one that becomes the app's main window.
  func showsTheSame(raising number: CGWindowID, front: pid_t?) -> Bool {
    guard let window = windows.first(where: { $0.number == number }) else { return true }
    let grid = Grid(windows)
    return grid.picture(of: self) == grid.picture(of: raising([window], front: front))
  }

  // The windows to raise, one after the other, so that the user sees again what they saw before a window of the app came
  // over it. Only those they saw there: a raised window shows in full for a moment, so one that was hidden behind others
  // would flash up. macOS puts a raised window right below those of the app with the focus, `front`, so where the app came
  // over that one too, its window goes first.
  func toRaise(over pid: pid_t, in now: WindowOrder, front: pid_t? = nil) -> [Window] {
    guard windows != now.windows else { return [] }
    let place = Dictionary(now.windows.map { ($0.number, $0) }) { first, _ in first }
    // As they are placed now, since the user may have moved one meanwhile.
    let before = WindowOrder(windows: windows.compactMap { place[$0.number] })
    let grid = Grid(now.windows)
    let seen = grid.picture(of: before)
    var raised = Set<CGWindowID>(), list: [Window] = []
    while true {
      let shown = grid.picture(of: now.raising(list, front: front))
      let missing = zip(seen, shown).compactMap { was, now in was != now && was?.pid != pid && now?.pid == pid ? was?.number : nil }
        + (list.isEmpty ? [] : zip(seen, shown).compactMap { was, now in was != now && was?.pid != pid && now?.pid != pid ? was?.number : nil })
      let more = raised.union(missing)
      guard more.count > raised.count else { return list }
      raised = more
      list = before.leading(before.windows.filter { raised.contains($0.number) }.reversed(), over: pid, in: now, front: front)
    }
  }

  // The order after these were raised, as macOS does it: to the front, or right below the frontmost window of the app with
  // the focus.
  func raising(_ list: [Window], front: pid_t?) -> WindowOrder {
    var result = windows
    for window in list {
      guard let at = result.firstIndex(where: { $0.number == window.number }) else { continue }
      let moved = result.remove(at: at)
      let lead = moved.pid == front ? nil : result.firstIndex { $0.pid == front }
      result.insert(moved, at: lead.map { $0 + 1 } ?? 0)
    }
    return WindowOrder(windows: result)
  }

  // The screen cut along the edges of the windows, so each piece shows one window as a whole.
  private struct Grid {
    let xs: [CGFloat]
    let ys: [CGFloat]

    init(_ windows: [Window]) {
      xs = Set(windows.flatMap { [$0.bounds.minX, $0.bounds.maxX] }).sorted()
      ys = Set(windows.flatMap { [$0.bounds.minY, $0.bounds.maxY] }).sorted()
    }

    // The window on top in each piece.
    func picture(of order: WindowOrder) -> [Window?] {
      let width = max(0, xs.count - 1), height = max(0, ys.count - 1)
      var cells = [Window?](repeating: nil, count: width * height)
      for window in order.windows {
        for row in 0..<height where ys[row] >= window.bounds.minY && ys[row] < window.bounds.maxY {
          for column in 0..<width where xs[column] >= window.bounds.minX && xs[column] < window.bounds.maxX && cells[row * width + column] == nil {
            cells[row * width + column] = window
          }
        }
      }
      return cells
    }
  }

  // Where the user would see something move as an app shows these windows and theirs are raised over them again. macOS puts them
  // right below those of the app in front.
  func placesDisturbed(by shown: [Window], front: pid_t?) -> [CGRect] {
    guard let pid = shown.first?.pid else { return [] }
    let now = WindowOrder(windows: windows + shown).raising(shown.reversed(), front: front)
    let raised = toRaise(over: pid, in: now, front: front)
    // Of several raised, each is over the others until the next one.
    return shown.map(\.bounds) + raised.enumerated().flatMap { index, window in
      raised.dropFirst(index + 1).map { $0.bounds.intersection(window.bounds) }.filter { !$0.isEmpty }
    }
  }

  // What an app shown now cannot come over: macOS puts it right below this window of the app in front, over its others.
  func staysOnTop(of front: pid_t?) -> [CGRect] { windows.first { $0.pid == front }.map { [$0.bounds] } ?? [] }

  private func leading(_ list: [Window], over pid: pid_t, in now: WindowOrder, front: pid_t?) -> [Window] {
    guard let lead = windows.first(where: { window in window.pid == front && window.pid != pid && now.windows.contains { $0.number == window.number } }),
          let highest = now.windows.firstIndex(where: { $0.pid == pid }), let position = now.windows.firstIndex(where: { $0.number == lead.number }),
          highest < position, list.first != lead else { return list }
    return [lead] + list
  }

  // Whether only windows of the app with the focus are over this one.
  func isNext(_ window: Window, to front: pid_t?) -> Bool {
    windows.firstIndex { $0.number == window.number }.map { windows[..<$0].allSatisfy { $0.pid == front } } ?? false
  }

  func others(than pid: pid_t) -> [CGWindowID] { windows.filter { $0.pid != pid }.map(\.number) }

  // This order with the other apps' windows as the user has them `now`, and each of the app's own still in front of the
  // window it was in front of, apart from those the user brought up, which do not take it along.
  func adopting(_ now: WindowOrder, apartFrom pid: pid_t) -> WindowOrder {
    var result = now.windows.filter { $0.pid != pid }
    let users = result, place = Dictionary(windows.enumerated().map { ($1.number, $0) }) { first, _ in first }
    let broughtUp = Set(users.enumerated().filter { offset, window in
      place[window.number].map { was in users[offset...].contains { place[$0.number].map { $0 < was } == true } } == true
    }.map(\.element.number))
    for (offset, window) in windows.enumerated().reversed() where window.pid == pid {
      let behind = windows[(offset + 1)...].first { next in !broughtUp.contains(next.number) && result.contains { $0.number == next.number } }
      result.insert(window, at: behind.flatMap { next in result.firstIndex { $0.number == next.number } } ?? result.count)
    }
    return WindowOrder(windows: result)
  }

  // This order with the windows other apps opened meanwhile, each in front of the one it is in front of `now`.
  func adding(_ now: WindowOrder, apartFrom pid: pid_t) -> WindowOrder {
    var result = windows
    for (offset, window) in now.windows.enumerated().reversed() where window.pid != pid && !result.contains(where: { $0.number == window.number }) {
      let behind = now.windows[(offset + 1)...].first { next in result.contains { $0.number == next.number } }
      result.insert(window, at: behind.flatMap { next in result.firstIndex { $0.number == next.number } } ?? result.count)
    }
    return WindowOrder(windows: result)
  }
}

// Which app gets the focus back while an agent's action runs: the one the user was in last.
struct FocusKeeper {
  let app: pid_t
  private(set) var users: pid_t?
  private var isTaken = false
  // The user went to the app themselves, so it keeps the focus.
  private(set) var isLeft = false
  private var returns = 0
  private var looksElsewhere = 0

  init(app: pid_t, users: pid_t?) { (self.app, self.users) = (app, users == app ? nil : users) }

  // `userSwitched` is asked once, as the app comes to the front, and then they stay in it.
  mutating func appToReturnTo(front: pid_t?, userSwitched: () -> Bool) -> pid_t? {
    guard front == app else {
      if let front { users = front }
      (isTaken, isLeft) = (false, false)
      looksElsewhere += 1
      if looksElsewhere == focusSettledLooks { returns = 0 }
      return nil
    }
    looksElsewhere = 0
    if !isTaken { (isTaken, isLeft) = (true, userSwitched()) }
    guard !isLeft, returns < maxFocusReturns, let users else { return nil }
    returns += 1
    return users
  }
}

// One action's view of what the user had. The thread that runs the action and the one that watches it take turns.
final class UsersView: Sendable {
  private struct State {
    // The order to keep, and that of the other apps' windows when last looked at.
    var order: WindowOrder
    var seen: [CGWindowID]
    var keeper: FocusKeeper?
    var latest: WindowOrder
    var movedAt = 0.0
    // When the user last held Command after pressing Tab with it.
    var switchedAt = -Double.infinity
    var isSwitching = false
    var raises = 0
    var scriptRuns = false
    // Whether the app asked for the user's attention before the action, which stays.
    var wasAsking = false
    // Whether the focus went back, for the reply.
    var returnedFocus = false
  }

  let front: NSRunningApplication?
  private let state: Mutex<State>

  // When Backstage last raised a window or gave the focus back, for any action.
  private static let ownMoveAt = Mutex(-Double.infinity)
  private init(front: NSRunningApplication?, order: WindowOrder) {
    self.front = front
    state = Mutex(State(order: order, seen: [], latest: order))
  }

  static func now() -> UsersView { UsersView(front: onMain { NSWorkspace.shared.frontmostApplication }, order: .now()) }

  // Gives the focus back and uncovers the user's windows. Returns whether the app had taken the focus.
  @discardableResult
  func restore(from pid: pid_t) -> Bool {
    look(at: pid, hasActed: hasActed(currentConnection()))
    return state.withLock { state in
      defer { state.returnedFocus = false }
      return state.returnedFocus
    }
  }

  // Runs an action, or starts an app, and puts back the focus and the windows the moment the app takes either, so it
  // hardly shows and what the user types meanwhile stays theirs. `pid` is asked each time, since an app that is starting
  // has none at first. The thread runs on a locked screen too, where it does nothing, since the user may unlock it.
  func keptClear<T>(of pid: @escaping @Sendable () -> pid_t?, every gap: TimeInterval = watchGapSeconds, _ body: () throws -> T) rethrows -> T {
    let connection = currentConnection()
    let isOver = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
    Thread.detachNewThread { [self] in
      repeat {
        if let pid = pid() { look(at: pid, hasActed: hasActed(connection)) }
      } while isOver.wait(timeout: .now() + gap) == .timedOut
      ended.signal()
    }
    defer {
      isOver.signal()
      ended.wait()
      if let pid = pid(), hasActed(connection) { finish(pid) }
    }
    return try body()
  }

  // The same for a change that is not reported through `acting`.
  static func keeping(from app: AppIdentity, _ body: () throws -> JSON) throws -> JSON {
    let view = UsersView.now()
    return try view.keptClear(of: { app.pid }) {
      // Also after a change that failed, such as a window that asks about unsaved work instead of closing.
      defer { view.restore(from: app.pid) }
      var result = try body()
      if view.restore(from: app.pid) { result["focus_returned"] = true }
      return result
    }
  }

  // What the user agreed to have in front, such as a click with foreground: true, is not covered while it lasts.
  // The same goes for an app whose windows Backstage is arranging itself. Other apps are watched as always.
  private static let comingForward = Mutex<[pid_t: Int]>([:])

  static func whileForward<T>(_ pid: pid_t, _ body: () throws -> T) rethrows -> T {
    comingForward.withLock { $0[pid, default: 0] += 1 }
    defer { comingForward.withLock { $0[pid] = $0[pid].flatMap { $0 > 1 ? $0 - 1 : nil } } }
    return try body()
  }

  // Puts a window back where it was, also when the app does not take it at once. Not through the effect gate, like the
  // focus: it is given back after a stop too. `moved` are the places Backstage gave it, if somebody could have moved it since: then
  // it stays with them. An app that hangs may come to those only later.
  @discardableResult
  static func putBack(_ window: AXUIElement, number: CGWindowID, at origin: CGPoint, from moved: [CGPoint]? = nil) -> Bool {
    AXUIElementSetMessagingTimeout(window, raiseTimeoutSeconds)
    let temporary = moved ?? windowOrigin(number).map { [$0] }
    // One between the places slides there or back. One that stays between them was put there by somebody else.
    @Sendable func isLeftAlone(_ places: [CGPoint]) -> Bool {
      guard let now = windowOrigin(number), isOnTheWay(now, from: origin, to: places) else { return false }
      if isAt(now, [origin] + places) { return true }
      sleep(seconds: slideSeconds)
      return windowOrigin(number).map { isAt($0, [origin] + places) } == true
    }
    var left = frame(of: window)?.origin
    // One that does not answer is left for later, so it does not hold up the reply.
    for _ in 0..<putBackTries where left != nil {
      if let moved, !isLeftAlone(moved) { return false }
      AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue(origin))
      var end = Date().addingTimeInterval(raiseShowSeconds)
      repeat {
        let now = frame(of: window)?.origin
        // One that slides there is on its way.
        if now != left { end = Date().addingTimeInterval(raiseShowSeconds) }
        left = now
        if left == origin { return true }
        sleep(seconds: raisePollSeconds)
      } while left != nil && Date() < end
    }
    // The app may answer again later. Until then the window stands where Backstage left it, unless somebody moves it.
    guard let temporary else { return false }
    let found = Exclusive(window)
    // A quit waits for it, since nobody else would put the window back.
    RequestActivity.startedCleanup()
    DispatchQueue.global(qos: .utility).async {
      defer { RequestActivity.ended() }
      for _ in 0..<lateTries {
        // No window answers while the screen is locked.
        repeat { sleep(seconds: lateTrySeconds) } while isScreenLocked()
        guard isLeftAlone(temporary) else { return }
        let isDone = found.withLock { window in
          AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue(origin)) == .success && frame(of: window)?.origin == origin
        }
        if isDone { return }
      }
    }
    return false
  }

  // Whether the user went to the app themselves since the action began.
  var isLeftToUser: Bool { state.withLock { $0.keeper?.isLeft == true } }

  // A script can bring its app's windows up also when it only reads, which is no effect.
  func noteScript() { state.withLock { $0.scriptRuns = true } }

  // A refusal before dispatch cannot have moved a window or taken the focus.
  private func hasActed(_ connection: Connection?) -> Bool { connection?.effectBegan != false || state.withLock { $0.scriptRuns } }

  // Nothing is moved while the user is in the app themselves.
  private func look(at pid: pid_t, hasActed: Bool) {
    guard !isScreenLocked() || Configuration.actsLocked, Self.comingForward.withLock({ $0[pid] }) == nil, !MenuBarItems.isOpen(pid) else { return }
    state.withLock { state in
      let time = ProcessInfo.processInfo.systemUptime
      state.isSwitching = CGEventSource.flagsState(.hidSystemState).contains(.maskCommand)
        && (state.isSwitching || CGEventSource.keyState(.hidSystemState, key: tabKey))
      if state.isSwitching { state.switchedAt = time }
      if state.keeper?.app != pid { begin(pid, &state) }
      var active = onMain { NSWorkspace.shared.frontmostApplication?.processIdentifier }
      let switchedAt = state.switchedAt
      let users = state.keeper?.appToReturnTo(front: active) {
        !hasActed || time - switchedAt < switchSeconds || PointerActivity.clicked(within: switchSeconds)
      }
      if let users, let app = NSRunningApplication(processIdentifier: users), bringForward(app) {
        Self.ownMoveAt.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        (state.returnedFocus, active) = (true, users)
      }
      let now = WindowOrder.now()
      follow(now, of: pid, &state)
      guard hasActed, let active, active != pid else { return }
      if !state.wasAsking, Attention.isAsked(by: pid) { Attention.takeBack(from: pid) }
      let raised = state.order.toRaise(over: pid, in: now, front: active)
      if raised.isEmpty, time - state.movedAt >= stillSeconds { state.raises = 0 }
      guard !raised.isEmpty, state.raises < maxRaises else { return }
      state.raises += 1
      Self.raise(raised, over: pid, front: active)
      Self.ownMoveAt.withLock { $0 = ProcessInfo.processInfo.systemUptime }
    }
  }

  private func begin(_ pid: pid_t, _ state: inout State) {
    // An action that began on a locked screen found the lock screen in front, which is no place to return to.
    let users = front?.bundleIdentifier == "com.apple.loginwindow" ? nil : front
    state.keeper = FocusKeeper(app: pid, users: users?.processIdentifier)
    state.seen = state.order.others(than: pid)
    state.wasAsking = Attention.isAsked(by: pid)
  }

  // Takes over what the user changed: another window in front, one more, or one less.
  private func follow(_ now: WindowOrder, of pid: pid_t, _ state: inout State) {
    if now != state.latest { (state.latest, state.movedAt) = (now, ProcessInfo.processInfo.systemUptime) }
    let others = now.others(than: pid)
    guard others != state.seen else { return }
    let isOwn = ProcessInfo.processInfo.systemUptime - Self.ownMoveAt.withLock { $0 } < ownMoveSeconds
    state.order = isOwn ? state.order.adding(now, apartFrom: pid) : state.order.adopting(now, apartFrom: pid)
    state.seen = others
  }

  // Before the reply goes out: what the app put up last.
  private func finish(_ pid: pid_t) {
    for _ in 0..<maxFinalPasses {
      let before = state.withLock { $0.raises }
      look(at: pid, hasActed: true)
      if state.withLock({ $0.raises }) == before { break }
    }
  }

  // Not through the effect gate: like the focus, this is given back after a stop too. Raising activates nothing.
  // Each window is waited for, since many apps only show it a little later and would come over the next one.
  static func raise(_ list: [WindowOrder.Window], over pid: pid_t? = nil, front: pid_t?) {
    var elements: [pid_t: [CGWindowID: AXUIElement]] = [:]
    // Looked up before the first is raised, so the windows move in one go.
    for pid in Set(list.map(\.pid)) where pid != getpid() {
      let application = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(application, raiseTimeoutSeconds)
      elements[pid] = Dictionary(listedWindows(of: application).compactMap { element in windowNumber(of: element).map { ($0, element) } }) { first, _ in first }
    }
    for window in list where !isShown(window, front: front) {
      // Accessibility calls on the own process run right here, and AppKit ends a process that touches a window off the
      // main thread.
      guard window.pid != getpid() else {
        onMain { NSApplication.shared.window(withWindowNumber: Int(window.number))?.orderFrontRegardless() }
        continue
      }
      if let element = elements[window.pid]?[window.number] {
        AXUIElementSetMessagingTimeout(element, raiseTimeoutSeconds)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
      }
      let end = Date().addingTimeInterval(raiseShowSeconds)
      while !isShown(window, front: front), Date() < end {
        // The app came over the user's own window meanwhile, which comes first.
        if window.pid != front, let pid, pid == WindowOrder.now().windows.first?.pid { return }
        sleep(seconds: raisePollSeconds)
      }
    }
  }

  // Shows a hidden app behind the user's windows. macOS puts its windows right below the front app's, over all others, where
  // they would show until those are raised again. So they come up behind the front window, the others are raised while
  // nothing is over them, and only then do the app's windows go back to their places. Where they do not fit behind it, the
  // app is just shown under a picture of what was there, and what it covers comes up again. One Backstage started `stays`
  // behind the front window, since beside it the user would see a window come up that they did not ask for.
  static func showBehind(_ app: NSRunningApplication, stays: Bool = false) {
    // Its order is kept here, and two that raise windows at once would mix them up.
    whileForward(app.processIdentifier) { bringUpBehind(app, stays: stays) }
  }

  private static func bringUpBehind(_ app: NSRunningApplication, stays: Bool) {
    let pid = app.processIdentifier
    guard onMain({ app.isHidden }) else { return }
    let before = WindowOrder.now(), front = onMain { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, raiseTimeoutSeconds)
    let isLocked = isScreenLocked(), listed = isLocked ? [] : listedWindows(of: application)
    let moves = movesBehind(before.windows.first { $0.pid == front }?.bounds, listed, stay: stays)
    guard moves.isEmpty, !isLocked else { return bringUp(app, over: before, moving: moves, stays: stays, front: front) }
    let shown = listed.compactMap { element -> WindowOrder.Window? in
      guard !boolAttribute(element, kAXMinimizedAttribute), let number = windowNumber(of: element), !OtherSpaces.isElsewhere(number), let box = frame(of: element) else { return nil }
      return WindowOrder.Window(number: number, pid: pid, bounds: box)
    }
    Cover.whileOver(before.placesDisturbed(by: shown, front: front), front: front) { bringUp(app, over: before, moving: [], stays: stays, front: front) }
  }

  private static func bringUp(_ app: NSRunningApplication, over before: WindowOrder, moving moves: [Move], stays: Bool, front: pid_t?) {
    let pid = app.processIdentifier
    // Not through the effect gate: whoever shows the app has passed it, and the places are given back after a stop too.
    func place(_ move: Move, at point: CGPoint) { AXUIElementSetAttributeValue(move.element, kAXPositionAttribute as CFString, axValue(point)) }
    for move in moves { place(move, at: move.behind) }
    // Always, whatever its place is now: macOS shifts a window that lies mostly beside the display, and no one can have moved
    // one that does not show.
    defer {
      for move in moves where !stays { putBack(move.element, number: move.number, at: move.original.origin) }
      // The screen follows a moment later, and what still stands in a corner must not be taken for covering something.
      let end = Date().addingTimeInterval(raiseShowSeconds * 5)
      while !stays, !moves.isEmpty, Date() < end, WindowOrder.now().windows.contains(where: { window in
        moves.contains { $0.number == window.number && $0.original.origin != window.bounds.origin }
      }) { sleep(seconds: raisePollSeconds) }
    }
    // An app may tell the new place before its window has it.
    let behind = Dictionary(moves.map { ($0.number, $0.behind) }) { first, _ in first }
    // A browser that was read slides there, for about 0.25 s also while it is hidden, and would show on its way.
    let moved = Date().addingTimeInterval(slideSeconds)
    while !moves.isEmpty, Date() < moved, !stand(at: behind) { sleep(seconds: raisePollSeconds) }
    _ = onMain { app.unhide() }
    // What it covers comes up again here also when no action follows that would see to it.
    guard !isScreenLocked() else { return }
    let deadline = Date().addingTimeInterval(showSeconds)
    while !WindowOrder.now().windows.contains(where: { window in moves.isEmpty ? window.pid == pid : moves.contains { $0.number == window.number } }), Date() < deadline {
      sleep(seconds: raisePollSeconds)
    }
    raiseAll(of: before, over: pid, with: stays ? [] : moves, front: front, until: deadline)
    // A window that comes to another display is put over all others there, so it first comes to a corner of that one.
    let hopping = moves.filter { $0.corner != nil }
    guard !hopping.isEmpty else { return }
    for move in hopping { if let corner = move.corner { place(move, at: corner) } }
    raiseAll(of: before, over: pid, with: moves, front: front, until: Date().addingTimeInterval(showSeconds))
  }

  // Whether each of these windows is where it was sent. One the window server does not know counts, since nothing will move it.
  // Asked of all windows, because a question about a single one finds none that is hidden.
  static func stand(at places: [CGWindowID: CGPoint]) -> Bool {
    serverWindows().allSatisfy { window in places[window.id].map { $0 == window.frame.origin } ?? true }
  }

  // Puts each window a starting app shows where the front window covers it, once, so it does not come up beside it.
  static func placeBehindFront(_ pid: pid_t, except placed: inout Set<CGWindowID>) {
    let front = onMain { NSWorkspace.shared.frontmostApplication?.processIdentifier }, windows = WindowOrder.now().windows
    guard !isScreenLocked(), front != pid, let cover = windows.first(where: { $0.pid == front })?.bounds,
          windows.contains(where: { $0.pid == pid && !placed.contains($0.number) }) else { return }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, raiseTimeoutSeconds)
    for element in listedWindows(of: application) {
      guard let number = windowNumber(of: element), placed.insert(number).inserted, let box = frame(of: element), let place = placeBehind(cover, for: box.size) else { continue }
      AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axValue(place))
    }
  }

  // Raises what the app's windows would cover at their own places. The app orders them again a moment after they are there,
  // and may put them over what was just raised, so the order gets the time to settle.
  private static func raiseAll(of before: WindowOrder, over pid: pid_t, with moves: [Move], front: pid_t?, until deadline: Date) {
    let places = Dictionary(moves.map { ($0.number, $0.original) }) { first, _ in first }
    var settled = 0
    while settled < 2, Date() < deadline {
      sleep(seconds: showSettleSeconds)
      let back = WindowOrder(windows: WindowOrder.now().windows.map { WindowOrder.Window(number: $0.number, pid: $0.pid, bounds: CGRect(origin: places[$0.number]?.origin ?? $0.bounds.origin, size: $0.bounds.size)) })
      let covered = before.toRaise(over: pid, in: back, front: front)
      settled = covered.isEmpty ? settled + 1 : 0
      ownMoveAt.withLock { $0 = ProcessInfo.processInfo.systemUptime }
      raise(covered, front: front)
      ownMoveAt.withLock { $0 = ProcessInfo.processInfo.systemUptime }
    }
  }

  private struct Move {
    let element: AXUIElement
    let number: CGWindowID
    let original: CGRect
    // Where the front window covers it, and on another display than its own also the corner of that one.
    let behind: CGPoint
    let corner: CGPoint?
  }

  // Empty unless every window that would show fits behind the front one.
  private static func movesBehind(_ cover: CGRect?, _ elements: [AXUIElement], stay: Bool) -> [Move] {
    guard let cover else { return [] }
    let screens = displays().map(\.frame)
    func display(of box: CGRect) -> CGRect? { screens.max { $0.intersection(box).area < $1.intersection(box).area } }
    var moves: [Move] = []
    for element in elements where !boolAttribute(element, kAXMinimizedAttribute) {
      AXUIElementSetMessagingTimeout(element, raiseTimeoutSeconds)
      // One on another Space covers nothing here, and moving it brings it to this one.
      if let number = windowNumber(of: element), OtherSpaces.isElsewhere(number) { continue }
      guard let box = frame(of: element), let number = windowNumber(of: element), let place = placeBehind(cover, for: box.size),
            isSettable(element, kAXPositionAttribute), !boolAttribute(element, "AXFullScreen") else { return [] }
      let own = display(of: box)
      let corner = own.flatMap { stay || $0 == display(of: cover) ? nil : cornerPlace(for: box.size, on: $0, among: screens) }
      guard stay || own == display(of: cover) || corner != nil else { return [] }
      moves.append(Move(element: element, number: number, original: box, behind: place, corner: corner))
    }
    return moves
  }

  private static func isShown(_ window: WindowOrder.Window, front: pid_t?) -> Bool { WindowOrder.now().isNext(window, to: front) }
}

private func isAt(_ point: CGPoint, _ places: [CGPoint]) -> Bool { places.contains { hypot($0.x - point.x, $0.y - point.y) <= 1.5 } }

// Whether a window stands where Backstage put it, or on the way there or back.
func isOnTheWay(_ point: CGPoint, from origin: CGPoint, to places: [CGPoint]) -> Bool {
  ([origin] + places).contains { place in
    let way = CGVector(dx: place.x - origin.x, dy: place.y - origin.y), length = way.dx * way.dx + way.dy * way.dy
    let part = length == 0 ? 0 : min(max(((point.x - origin.x) * way.dx + (point.y - origin.y) * way.dy) / length, 0), 1)
    return hypot(origin.x + part * way.dx - point.x, origin.y + part * way.dy - point.y) <= 1.5
  }
}
