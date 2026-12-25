// The user's pointer input as it happens, kept apart from the rules in Presence.swift that act on it: which app's
// window took each scroll, drag and click, and when Backstage itself last posted input to the whole system.

import AppKit
import Synchronization

enum PointerActivity {
  // How long input counts as the user working in an app.
  static let recentSeconds = 2.0

  private struct Times {
    var ownSystemInputAt = Date.distantPast
    // The apps whose windows took the user's scrolling, dragging or clicking, with when they last did.
    var inputTimes: [pid_t: Date] = [:]
    var pressAt: Date?
    // When the user last clicked in each app's windows.
    var presses: [pid_t: Date] = [:]
  }

  private static let times = Mutex(Times())

  // The app the last press went to, which its drag goes on to wherever the pointer moves; and the owners of the
  // windows events went to, since a window keeps its owner.
  @MainActor private static var lastPressPid: pid_t?
  @MainActor private static var windowOwners: [Int: pid_t] = [:]
  private static let maxWindowOwners = 256
  @MainActor private static var monitor: Any?

  // A window in the background takes scrolling, dragging and clicks without its app coming forward, so the app of the
  // window each went to is noted as it happens. Moving the pointer across a window on the way elsewhere is not
  // counted. Events Backstage posted carry its process id and are left out. Started once, on the main thread.
  @MainActor static func start() {
    let ownPid = Int64(getpid())
    let types: NSEvent.EventTypeMask = [.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown,
      .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    // AppKit calls a global monitor on the main thread.
    monitor = NSEvent.addGlobalMonitorForEvents(matching: types) { event in
      MainActor.assumeIsolated { note(event, ownPid: ownPid) }
    }
  }

  @MainActor private static func note(_ event: NSEvent, ownPid: Int64) {
    guard let input = event.cgEvent, input.getIntegerValueField(.eventSourceUnixProcessID) != ownPid else { return }
    let isDrag = [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(event.type)
    let pid = isDrag ? lastPressPid : owner(ofWindow: event.windowNumber)
    if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { lastPressPid = pid }
    guard let pid else { return }
    let now = Date(), isPress = pid == lastPressPid && !isDrag && event.type != .scrollWheel
    times.withLock { times in
      if isPress { (times.pressAt, times.presses[pid]) = (now, now) }
      times.inputTimes = times.inputTimes.filter { now.timeIntervalSince($0.value) < recentSeconds }
      times.inputTimes[pid] = now
    }
  }

  // Whether the user scrolled, dragged or clicked in one of the app's windows within the last two seconds.
  static func recentInput(in pid: pid_t) -> Bool {
    let time = times.withLock { $0.inputTimes[pid] }
    return time.map { Date().timeIntervalSince($0) < recentSeconds } ?? false
  }

  // Whether the user clicked in one of the app's windows within the last seconds.
  static func clicked(in pid: pid_t, within seconds: Double) -> Bool {
    times.withLock { $0.presses[pid] }.map { Date().timeIntervalSince($0) < seconds } ?? false
  }

  // Whether the user has just clicked anything, which may have brought an app forward: its window, its icon in the Dock, or a
  // link or notice in another app.
  static func clicked(within seconds: Double) -> Bool {
    times.withLock { $0.pressAt.map { Date().timeIntervalSince($0) < seconds } ?? false }
  }

  // When Backstage last posted input to the whole system (a click with foreground) or put the pointer back.
  static func noteOwnSystemInput() {
    times.withLock { $0.ownSystemInputAt = Date() }
  }

  static var secondsSinceOwnSystemInput: Double {
    times.withLock { Date().timeIntervalSince($0.ownSystemInputAt) }
  }

  @MainActor private static func owner(ofWindow number: Int) -> pid_t? {
    guard number > 0 else { return nil }
    if let known = windowOwners[number] { return known }
    guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [JSON])?.first,
      let pid = (info[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }) else { return nil }
    if windowOwners.count >= maxWindowOwners { windowOwners.removeAll() }
    windowOwners[number] = pid
    return pid
  }
}
