// The user working in the app an agent is about to act in, where the agent's input would mix with theirs, and a
// locked screen, where windows cannot be read or operated.

import AppKit

// Typing and clicking go to the front app wherever the pointer is.
private let directedInput: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
// Moving the pointer and scrolling reach the window under the pointer, which may belong to another app, as when the
// user reads in another window while this app stays in front.
private let pointerInput: [CGEventType] = [.mouseMoved, .scrollWheel, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
// Backstage's own clicks with foreground go through the whole system, which keeps their time with the user's.
private let ownPostedInput: Set<CGEventType> = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
// The system may stamp posted input a moment after the post returns.
private let ownInputMarginSeconds = 0.1

// How long ago the user last gave input of these types, from the system's own times. The HID state keeps no time for
// scrolling, so that comes from the session state, which input posted to a process does not reach either. A time no
// newer than Backstage's own system-wide input of that type may be Backstage's, and is not counted.
private func secondsSinceUserInput(_ types: [CGEventType]) -> Double {
  let own = PointerActivity.secondsSinceOwnSystemInput
  return types.map { type -> Double in
    let seconds = CGEventSource.secondsSinceLastEventType(type == .scrollWheel ? .combinedSessionState : .hidSystemState, eventType: type)
    return ownPostedInput.contains(type) && seconds >= own - ownInputMarginSeconds ? .infinity : seconds
  }.min() ?? .infinity
}

// The visible window under the pointer, top first, belongs to the app.
private func pointerIsOverWindow(of pid: pid_t) -> Bool {
  guard let location = CGEvent(source: nil)?.location,
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [JSON]
  else { return false }
  let top = windows.first { window in
    guard (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
      let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
    return frame.contains(location)
  }
  return (top?[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) == pid } ?? false
}

// HID event ages are system-wide. After an explicit activation, older events belong to
// the previous front app. PointerActivity already attributes its events to a process.
func recentFrontInput(age: TimeInterval, sinceActivation: TimeInterval?, now: TimeInterval) -> Bool {
  guard age < PointerActivity.recentSeconds else { return false }
  guard let sinceActivation else { return true }
  return age <= now - sinceActivation
}

// The user works in an app when they scrolled, dragged or clicked in one of its windows, in front or behind, and in
// the front app also when they typed or clicked anywhere, or moved the pointer over its window on top. When the
// running request brought the app forward itself, as a foreground step of run_actions does, input from before that
// went to the app in front then and does not count; `sinceActivation` gives such a moment too.
func requireUserNotWorking(in app: AppIdentity, sinceActivation: TimeInterval? = nil) throws {
  let activated = [sinceActivation, currentConnection()?.activation(of: app.pid)].compactMap { $0 }.min()
  func recent(_ types: [CGEventType]) -> Bool {
    recentFrontInput(age: secondsSinceUserInput(types), sinceActivation: activated, now: ProcessInfo.processInfo.systemUptime)
  }
  let working = PointerActivity.recentInput(in: app.pid)
    || (onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == app.pid
      && (recent(directedInput) || (recent(pointerInput) && pointerIsOverWindow(of: app.pid))))
  guard !working else {
    if activated != nil {
      throw HelperError(code: "user_active", message: "Input was detected in \(app.name) after Backstage brought it forward, so nothing more was sent there. Read the state again before going on, or ask the user.")
    }
    throw HelperError(code: "user_active", message: "The user is working in \(app.name) right now, so nothing was done there. Try again in a few seconds, or ask the user.")
  }
}

// While the screen is locked, macOS keeps the windows out of the accessibility tree (the app stands in for each of
// them) and out of ScreenCaptureKit, so window requests stop here with a clear reason. The app's menu bar stays
// readable and its items still work, so reading the menu bar and pressing its items go on. Ready operations go
// through scripting and EventKit, not windows, and are not stopped.
func isScreenLocked() -> Bool {
  let session = CGSessionCopyCurrentDictionary() as? [String: Any]
  return session?["CGSSessionScreenIsLocked"] as? Bool == true
}

func requireScreenUnlocked(_ method: String, params: JSON, app: AppIdentity, session: ApprovalSession) throws {
  guard isScreenLocked(), !worksWhileLocked(method, params: params, app: app, session: session),
    !worksOnLockedWindows(method, params: params) else { return }
  let windows = Preferences.worksInWindowsWhileLocked
    ? " The user also allows screenshot, click_at with x and y, and press_key and type_text without an element; they work from screenshots and are never verified."
    : ""
  throw HelperError(
    code: "screen_locked",
    message: "The Mac's screen is locked, so app windows cannot be read until the user unlocks it. Still available: ready operations (list_operations), and the app's menu bar: get_window_state with menu_bar: true, then press on its menu items.\(windows) Do not try to unlock it; wait or tell the user.")
}

private let menuRoles: Set<String> = ["AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem"]

private func worksWhileLocked(_ method: String, params: JSON, app: AppIdentity, session: ApprovalSession) -> Bool {
  func isMenu(_ number: Any?) -> Bool {
    // An element that cannot be found is not a menu, so the request stays refused while locked.
    guard let number = number as? Int, let element = try? session.table.element(number, pid: app.pid) else { return false }
    return stringAttribute(element, kAXRoleAttribute).map(menuRoles.contains) ?? false
  }
  switch method {
  case "get_window_state":
    if let root = params["root"] { return isMenu(root) }
    return params["menu_bar"] as? Bool == true || params["menu_extras"] as? Bool == true
  case "press":
    return isMenu(params["element"])
  // Sound needs no window; only a press on a window's element does.
  case "record_audio":
    return params["press"] == nil || isMenu(params["press"])
  // Hiding and showing go through the app, and menus stay readable and usable while locked.
  case "set_app_state", "list_menu_commands", "run_menu_command":
    return true
  case "run_actions":
    guard let steps = params["steps"] as? [JSON], !steps.isEmpty else { return false }
    return steps.allSatisfy { $0["tool"] as? String == "press" && isMenu($0["element"]) }
  default:
    return false
  }
}
