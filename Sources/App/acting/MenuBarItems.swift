// An app's own item on the right of the menu bar (NSStatusItem, SwiftUI's MenuBarExtra). It opens a menu, a popover or
// a panel over the user's work, which also takes the keyboard while the front app stays the same. So it opens only with
// `foreground: true`, and what Backstage opened does not stay: it closes when the agent presses the item again, as soon
// as the user types, and once no request has worked in the app for a while. Then the keyboard goes back by itself, and
// so does the focus where the app came to the front with its panel.
// A menu button in a window opens the same way, since it does not tell whether it opens a menu: the one that adds an alarm in
// Clock opens a sheet. A menu closes like that of an item, and anything else is a part of the window that stays.

import AppKit
import ApplicationServices
import Synchronization

let menuBarItemRequiresUser = HelperError(code: "menu_requires_user", message: "This item in the menu bar opens a menu or panel over the user's work and takes their typing, so it was not sent. If get_window_state with menu_extras lists the command as a MenuItem, press that in the background. Otherwise use press on the item with foreground: true, when the user agreed (also in standing instructions) or list_apps says screen_free.")

private let howToGoOn = "It stays open in front of the user until you press the same item without foreground. get_window_state reads a panel, with menu_extras: true a menu or popover; screenshot shows it. It closes by itself when the user types or after 30 s without a request."

private let howToGoOnInWindow = "Its menu is open in front of the user. Press one of its MenuItems, or the same button without foreground to close it. It closes by itself when the user types or after 30 s without a request."

private let menuExtraSubrole = "AXMenuExtra"

func isMenuBarItem(_ element: AXUIElement, role: String, reader: MenuReader) throws -> Bool {
  try role == kAXMenuBarItemRole && reader.known { try reader.string(element, kAXSubroleAttribute) } == menuExtraSubrole
}

private func isMenuButton(_ element: AXUIElement) -> Bool { stringAttribute(element, kAXRoleAttribute) == kAXMenuButtonRole }

func isMenuBarItem(_ element: AXUIElement) -> Bool {
  stringAttribute(element, kAXRoleAttribute) == kAXMenuBarItemRole && stringAttribute(element, kAXSubroleAttribute) == menuExtraSubrole
}

// Why an item Backstage opened closes, or nil while it stays. Times are the system's uptime.
enum MenuBarItemEnd: Equatable {
  // By the agent's press, the user, or the app itself.
  case closed
  case userTyped
  case leftAlone
  // The user clicked in the app, so what is open is theirs and stays.
  case usersOwn

  static let idleSeconds = 30.0

  static func due(isShown: Bool, userClicked: Bool, openedAt: TimeInterval, usedAt: TimeInterval, lastKeyAt: TimeInterval, now: TimeInterval) -> MenuBarItemEnd? {
    if !isShown { return .closed }
    if userClicked { return .usersOwn }
    if lastKeyAt > openedAt { return .userTyped }
    return now - usedAt >= idleSeconds ? .leftAlone : nil
  }
}

enum MenuBarItems {
  // buttonMenu hangs on a menu button in a window.
  private enum Kind { case menu, popover, window, buttonMenu }

  private struct Opened {
    let pid: pid_t
    let kind: Kind
    let item: AXUIElement
    // The menu, popover or window that came up.
    let part: AXUIElement
    let user: NSRunningApplication?
    let session: ObjectIdentifier
    let openedAt: TimeInterval
    var usedAt: TimeInterval
    // One presses the item to close it: a second press would open it again.
    var isClosing = false
  }

  private static let opened = Exclusive<[pid_t: Opened]>([:])
  // Those that became the user's, which a press must not close. A panel does not tell which item it belongs to.
  private static let usersOwn = Exclusive<[Opened]>([])
  // The apps whose item closed because the user typed, for the next request of the session that opened it.
  private static let interrupted = Mutex<[pid_t: (session: ObjectIdentifier, at: TimeInterval)]>([:])

  // An app that shows a menu does not answer the press that opened it until the menu is closed.
  private static let pressSeconds: Float = 0.5
  private static let showSeconds = 1.0
  // A menu shows at once; a sheet or window is for the report of what changed.
  private static let buttonMenuSeconds = 0.5
  private static let menuStaysSeconds = 0.2
  private static let keySeconds = 0.3
  private static let closeSeconds = 0.8
  private static let pollSeconds = 0.02
  private static let watchSeconds = 0.05
  private static let lockedSeconds = 0.5
  private static let lockShowSeconds = 0.1
  private static let interruptedSeconds = 60.0

  private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

  // The menu, popover or panel Backstage opened in this app and nobody has closed.
  static func shownPart(of pid: pid_t) -> AXUIElement? {
    opened.withLock { $0[pid] }.flatMap { isShown($0) ? $0.part : nil }
  }

  // The number of its window, which a menu does not tell: the app has one window on the screen at the level of menus or
  // panels that holds the middle of it.
  static func windowNumber(ofPart part: AXUIElement, pid: pid_t) -> CGWindowID? {
    if let number = App.windowNumber(of: part) { return number }
    guard let box = frame(of: part) else { return nil }
    let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let found = listed.first { info in
      guard info[kCGWindowOwnerPID as String] as? pid_t == pid, info[kCGWindowLayer as String] as? Int ?? 0 > 0,
            let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
      return frame.contains(CGPoint(x: box.midX, y: box.midY))
    }
    return found?[kCGWindowNumber as String] as? CGWindowID
  }

  // Whether what is open hangs on the item itself, as a menu or popover does, where a read of the menu bar finds it.
  static func showsInMenuBar(_ pid: pid_t) -> Bool {
    guard let open = opened.withLock({ $0[pid] }) else { return false }
    return [.menu, .popover].contains(open.kind) && isShown(open)
  }

  // Whether an element is such an item or in what hangs on one, which the windows of the app do not have.
  static func holds(_ element: AXUIElement, pid: pid_t) -> Bool {
    if isMenuBarItem(element) { return true }
    guard showsInMenuBar(pid) else { return false }
    let window = elementAttribute(element, kAXWindowAttribute)
    return window.map { window in !windows(of: AXUIElementCreateApplication(pid)).contains { CFEqual($0, window) } } ?? true
  }

  static func isOpen(_ pid: pid_t) -> Bool { opened.withLock { $0[pid] != nil } }

  static func noteUse(of pid: pid_t) { opened.withLock { $0[pid]?.usedAt = uptime } }

  // Told once, since the agent would otherwise only find its panel gone.
  static func requireNotInterrupted(in app: AppIdentity, session: AgentSession) throws {
    let wasInterrupted = interrupted.withLock { noted in
      guard let note = noted[app.pid], note.session == ObjectIdentifier(session) else { return false }
      noted[app.pid] = nil
      return uptime - note.at < interruptedSeconds
    }
    guard wasInterrupted else { return }
    throw HelperError(code: "user_active", message: "The user began to type, so what you had opened in \(app.name) in front of them was closed, and nothing was done now. Open it again later, or ask the user.")
  }

  // Nil where the press is not about opening or closing such an item.
  static func press(_ item: AXUIElement, app: AppIdentity, name: String?, foreground: Bool, session: AgentSession) throws -> JSON? {
    let isPress = name.map { $0 == "Press" || $0 == kAXPressAction } ?? true
    let isInWindow = isPress && isMenuButton(item)
    guard isInWindow || isPress && isMenuBarItem(item) else {
      guard !foreground else {
        throw HelperError(code: "invalid_request", message: "press takes foreground only for a MenuButton and for the app's own item in the menu bar, so nothing was pressed. Press this without foreground.")
      }
      return nil
    }
    let own = opened.withLock { $0[app.pid] }.flatMap { CFEqual($0.item, item) && isShown($0) ? $0 : nil }
    let isUsers = own.map(isClicked) ?? usersOwn.withLock { $0 }.contains { $0.pid == app.pid && CFEqual($0.item, item) && isShown($0) }
    let usersReply: JSON = ["delivery": "unchanged", "verified": true, "note": "It is open already, and it is the user's: they opened it or clicked in the app. Read it with get_window_state, a menu or popover with menu_extras: true, and leave closing it to them."]
    if isUsers { return usersReply }
    if !foreground {
      guard let own else {
        // The usual check refuses it.
        if isInWindow { return nil }
        throw menuBarItemRequiresUser
      }
      try beginEffect()
      let isClosed = close(own)
      let returned = isClosed && end(own, of: app.pid)
      var reply: JSON = ["delivery": "accessibility", "action": "close", "verified": isClosed]
      if returned { reply["focus_returned"] = true }
      return reply
    }
    if own != nil { return ["delivery": "unchanged", "verified": true, "note": isInWindow ? howToGoOnInWindow : howToGoOn] }
    if attachedParts(of: item)?.isEmpty == false { return usersReply }
    // Only one is watched for each app, so a second, such as a menu inside a panel, would leave the first open for good.
    if let other = opened.withLock({ $0[app.pid] }), isShown(other) {
      throw HelperError(code: "invalid_request", message: "Something else you opened in \(app.name) is still open in front of the user, so nothing was pressed. Close it first: press what opened it, without foreground. A menu inside a panel cannot be opened.")
    }
    return try isInWindow ? openButton(item, app: app, session: session) : open(item, app: app, session: session)
  }

  // The app stays behind, as with any press: a menu shows over the other apps all the same.
  private static func openButton(_ button: AXUIElement, app: AppIdentity, session: AgentSession) throws -> JSON {
    try waitForPause(app: app, session: session)
    guard boolAttribute(button, kAXEnabledAttribute) else { throw HelperError(code: "disabled", message: "The control is disabled. Read its state before acting.") }
    // Clock takes the press and does nothing while its window is not the key one.
    if !appIsActive(app), let window = elementAttribute(button, kAXWindowAttribute), let number = App.windowNumber(of: window), ShownForRequest.showForKeyWindow(app) {
      let application = AXUIElementCreateApplication(app.pid)
      // An app just started in the background names its window as the focused one before it takes itself for active.
      let isKey = { boolAttribute(application, kAXFrontmostAttribute) && elementAttribute(application, kAXFocusedWindowAttribute).map { CFEqual($0, window) } == true }
      // An app that is busy with something else drops the records.
      var tries = 0
      repeat {
        _ = try makeKeyInApp(window: number, app: app, try beginEffect())
        tries += 1
        let deadline = uptime + keySeconds
        while !isKey(), uptime < deadline { sleep(seconds: pollSeconds) }
      } while !isKey() && tries < 3
      try requirePauseInTyping()
    }
    AXUIElementSetMessagingTimeout(button, pressSeconds)
    defer { AXUIElementSetMessagingTimeout(button, 0) }
    let user = onMain { NSWorkspace.shared.frontmostApplication }
    let startedAt = uptime
    let outcome = try performAXAction(button, kAXPressAction)
    guard [.success, .failure, .cannotComplete].contains(outcome) else { throw axFailure(outcome, "pressing the button") }
    // From here, since a busy app can take the whole time of the press and open its menu after it.
    let lookedFrom = uptime
    func shownMenu() -> AXUIElement? { attachedParts(of: button)?.first { stringAttribute($0, kAXRoleAttribute) == kAXMenuRole } }
    var menu: AXUIElement?
    repeat {
      sleep(seconds: pollSeconds)
      guard let seen = shownMenu() else { continue }
      // Clock's button has an empty one for a moment as it opens the sheet.
      sleep(seconds: menuStaysSeconds)
      menu = shownMenu().flatMap { CFEqual($0, seen) ? $0 : nil }
    } while menu == nil && uptime < lookedFrom + buttonMenuSeconds
    guard let menu else {
      // An app that is slow to open a sheet answers late, and the report of what changed settles that too.
      return try pressReply(outcome == .cannotComplete ? .failure : outcome, "pressing the button", ["delivery": "accessibility", "action": kAXPressAction])
    }
    let new = Opened(pid: app.pid, kind: .buttonMenu, item: button, part: menu, user: user?.processIdentifier == app.pid ? nil : user, session: ObjectIdentifier(session), openedAt: startedAt, usedAt: uptime)
    keep(new)
    return ["delivery": "accessibility", "action": kAXPressAction, "verified": true, "note": howToGoOnInWindow]
  }

  private static func keep(_ new: Opened) {
    opened.withLock { $0[new.pid] = new }
    usersOwn.withLock { $0.removeAll { $0.pid == new.pid && CFEqual($0.item, new.item) } }
    interrupted.withLock { $0[new.pid] = nil }
    watch(new.pid, openedAt: new.openedAt)
  }

  // What opens would take the rest of what the user is typing, wherever that is.
  private static func waitForPause(app: AppIdentity, session: AgentSession) throws {
    if let connection = currentConnection() {
      try waitForUser(in: app, connection: connection) { _ in try requirePauseInTyping() }
      try AccessGate.require(app, session: session)
      try requireSameProcess(app)
    } else {
      try requirePauseInTyping()
    }
    guard !isScreenLocked() else { throw HelperError(code: "screen_locked", message: "The Mac's screen is locked, so nothing was opened in front of the user.") }
  }

  private static func open(_ item: AXUIElement, app: AppIdentity, session: AgentSession) throws -> JSON {
    try waitForPause(app: app, session: session)
    let user = onMain { NSWorkspace.shared.frontmostApplication }
    let application = AXUIElementCreateApplication(app.pid), windows = listedWindows(of: application)
    return try UsersView.whileForward(app.pid) {
      AXUIElementSetMessagingTimeout(item, pressSeconds)
      defer { AXUIElementSetMessagingTimeout(item, 0) }
      let startedAt = uptime
      let outcome = try performAXAction(item, kAXPressAction)
      guard [.success, .failure, .cannotComplete].contains(outcome) else { throw axFailure(outcome, "opening the item") }
      func newPart(within seconds: TimeInterval) -> AXUIElement? {
        let deadline = uptime + seconds
        repeat {
          if let part = attachedParts(of: item)?.first ?? listedWindows(of: application).first(where: { window in !windows.contains { CFEqual($0, window) } }) { return part }
          sleep(seconds: pollSeconds)
        } while uptime < deadline
        return nil
      }
      var part = newPart(within: showSeconds)
      // macOS keeps an app in the background from coming forward by itself, and some panels show only in the app in front.
      if part == nil, outcome != .cannotComplete, let running = try runningApplication(app) {
        try beginEffect()
        if bringForward(running) { part = newPart(within: showSeconds) }
      }
      if onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == app.pid { currentConnection()?.noteActivation(of: app.pid, at: startedAt) }
      guard let part else {
        guard outcome == .success else { throw axFailure(.cannotComplete, "opening the item") }
        return ["delivery": "accessibility", "action": kAXPressAction, "verified": false,
                "note": "The app took the press, but no menu or panel of it was seen. The item may have done something else, or closed what was open. Look before pressing it again."]
      }
      let role = stringAttribute(part, kAXRoleAttribute)
      let new = Opened(pid: app.pid, kind: role == kAXMenuRole ? .menu : role == kAXPopoverRole ? .popover : .window, item: item, part: part, user: user?.processIdentifier == app.pid ? nil : user, session: ObjectIdentifier(session), openedAt: startedAt, usedAt: uptime)
      keep(new)
      return ["delivery": "accessibility", "action": kAXPressAction, "verified": true, "note": howToGoOn]
    }
  }

  private static func requirePauseInTyping() throws {
    guard uptime - lastKeyAt() < PointerActivity.recentSeconds else { return }
    throw HelperError(code: "user_active", message: "The user is typing, and what the item opens would take their keys, so it was not opened. Try again in a moment.")
  }

  private static func lastKeyAt() -> TimeInterval { uptime - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) }

  // The open menu or the popover, which are children of the item; a closed menu is one too, but of no menu button seen so far (AppKit, Clock, Reminders, QuickTime Player). Nil when the app does not answer.
  static func attachedParts(of item: AXUIElement, copy: MenuReader.Copy = readAttribute) -> [AXUIElement]? {
    func read(_ element: AXUIElement, _ name: String) -> (answered: Bool, value: AnyObject?) {
      switch copy(element, name) {
      case .value(let value): (true, value)
      case .unreadable(.cannotComplete): (false, nil)
      default: (true, nil)
      }
    }
    let itemRole = read(item, kAXRoleAttribute), selected = read(item, kAXSelectedAttribute), children = read(item, kAXChildrenAttribute)
    guard itemRole.answered, selected.answered, children.answered else { return nil }
    let isOpen = selected.value as? Bool == true || itemRole.value as? String == kAXMenuButtonRole
    var parts: [AXUIElement] = []
    for child in children.value as? [AXUIElement] ?? [] {
      let role = read(child, kAXRoleAttribute)
      guard role.answered else { return nil }
      if role.value as? String == kAXPopoverRole || role.value as? String == kAXMenuRole && isOpen { parts.append(child) }
    }
    return parts
  }

  // Anywhere in the app, since a click can resize the panel it was in or keep the app from telling where that is.
  private static func isClicked(_ open: Opened) -> Bool {
    PointerActivity.clicked(in: open.pid, within: uptime - open.openedAt)
  }

  // An app that does not answer for a moment still shows it.
  private static func isShown(_ open: Opened) -> Bool {
    guard open.kind == .window else { return attachedParts(of: open.item)?.isEmpty != true }
    switch readAttribute(AXUIElementCreateApplication(open.pid), kAXWindowsAttribute) {
    case .value(let list): return (list as? [AXUIElement])?.contains { CFEqual($0, open.part) } == true
    case .unreadable(.cannotComplete): return true
    default: return false
    }
  }

  // Not through the effect gate, since it is also closed after a stop: it is given back like the focus. Who comes second
  // only waits for the first.
  private static func close(_ open: Opened) -> Bool {
    let isFirst = opened.withLock { all in
      guard let current = all[open.pid], current.openedAt == open.openedAt, !current.isClosing else { return false }
      all[open.pid]?.isClosing = true
      return true
    }
    if isFirst {
      if [.menu, .buttonMenu].contains(open.kind) {
        AXUIElementPerformAction(open.part, kAXCancelAction as CFString)
      } else {
        AXUIElementPerformAction(open.item, kAXPressAction as CFString)
      }
    }
    defer {
      if isFirst { opened.withLock { all in if all[open.pid]?.openedAt == open.openedAt { all[open.pid]?.isClosing = false } } }
    }
    let deadline = uptime + closeSeconds
    while isShown(open), uptime < deadline { sleep(seconds: pollSeconds) }
    return !isShown(open)
  }

  // Forgets it and gives the focus back where the app came to the front with it. Returns whether it did.
  @discardableResult
  private static func end(_ open: Opened, of pid: pid_t) -> Bool {
    let isCurrent = opened.withLock { all in
      guard all[pid]?.openedAt == open.openedAt else { return false }
      all[pid] = nil
      return true
    }
    guard isCurrent, let user = open.user, !isScreenLocked(), onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == pid else { return false }
    return bringForward(user)
  }

  private static func watch(_ pid: pid_t, openedAt: TimeInterval) {
    // A quit waits for it, since nobody else would close it, and it closes at once then.
    RequestActivity.startedCleanup()
    Thread.detachNewThread {
      defer { RequestActivity.ended() }
      while let open = opened.withLock({ $0[pid] }), open.openedAt == openedAt {
        // No app tells its windows then. What is open closes after the screen is unlocked, by the user's typing or its age.
        if isScreenLocked() {
          if RequestActivity.isRestarting { return }
          sleep(seconds: lockedSeconds)
          continue
        }
        // The click is asked for last: an app may take long to answer, and a click comes before the keys typed after it.
        let shown = isShown(open), keyAt = lastKeyAt()
        let end = RequestActivity.isRestarting ? .leftAlone : MenuBarItemEnd.due(isShown: shown, userClicked: isClicked(open), openedAt: openedAt,
                                     usedAt: opened.withLock { $0[pid]?.usedAt } ?? open.usedAt, lastKeyAt: keyAt, now: uptime)
        switch end {
        case nil:
          sleep(seconds: watchSeconds)
          continue
        case .usersOwn:
          usersOwn.withLock { $0 = $0.filter { !CFEqual($0.item, open.item) } + [open] }
          opened.withLock { all in if all[pid]?.openedAt == openedAt { all[pid] = nil } }
        case .userTyped:
          interrupted.withLock { $0[pid] = (open.session, uptime) }
          _ = close(open)
          Self.end(open, of: pid)
        case .leftAlone:
          _ = close(open)
          Self.end(open, of: pid)
        case .closed:
          // The windows may go a moment before the lock shows.
          sleep(seconds: lockShowSeconds)
          if isScreenLocked() { continue }
          Self.end(open, of: pid)
        }
        return
      }
    }
  }
}
