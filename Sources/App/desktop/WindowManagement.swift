// Windows as objects: listing them across apps and displays, moving, resizing and arranging them, minimizing,
// full screen, hiding apps, and closing windows or quitting apps. Accessibility makes every change and reads it
// back; the window server supplies what Accessibility cannot see (windows of apps agents may not use, other Spaces,
// a locked screen). Coordinates are global points with the origin at the top left of the main display, as
// Accessibility and the window server use them.

import AppKit
import ApplicationServices

// A frame counts as reached within this many points; apps round and clamp.
private let frameTolerance: CGFloat = 2
private let settleSeconds = 1.0
private let quitSeconds = 10.0
private let closeSeconds = 3.0

// MARK: Displays

struct Display {
  let id: CGDirectDisplayID
  let name: String
  let frame: CGRect
  // Without the menu bar and the Dock.
  let visible: CGRect
  let main: Bool
}

// NSScreen measures from the bottom left of the main display; windows are placed from its top left.
func displays() -> [Display] {
  onMain {
    let screens = NSScreen.screens
    guard let primaryHeight = screens.first?.frame.height else { return [] }
    let flip = { (rect: CGRect) in CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height) }
    return screens.compactMap { screen in
      guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
      return Display(id: CGDirectDisplayID(number.uint32Value), name: screen.localizedName, frame: flip(screen.frame),
                     visible: flip(screen.visibleFrame), main: screen == screens.first)
    }
  }
}

private func displayContaining(_ rect: CGRect, in all: [Display]) -> Display? {
  let center = CGPoint(x: rect.midX, y: rect.midY)
  return all.first { $0.frame.contains(center) } ?? all.max { $0.frame.intersection(rect).area < $1.frame.intersection(rect).area }
}

extension CGRect {
  var area: CGFloat { isNull ? 0 : width * height }
  fileprivate var json: [Int] { [wholePoints(minX), wholePoints(minY), wholePoints(width), wholePoints(height)] }
}

private func describe(_ display: Display) -> JSON {
  ["id": Int(display.id), "name": display.name, "frame": display.frame.json, "visible": display.visible.json, "main": display.main]
}

// MARK: Listing

struct ServerWindow {
  let id: CGWindowID
  let pid: pid_t
  let frame: CGRect
  let onScreen: Bool
  // Known only with Screen Recording, and only used to tell a document window from an app's own helper windows.
  let named: Bool
}

// Of a window on any layer.
func windowOrigin(_ number: CGWindowID) -> CGPoint? {
  guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], number) as? [[String: Any]])?.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == number }),
        let box = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
  return CGRect(dictionaryRepresentation: box as CFDictionary)?.origin
}

// The place of each window that shows on the screen, from the front. Only a list of those alone comes in that order.
func placesOnScreen() -> [CGWindowID: Int] {
  Dictionary(WindowOrder.now().windows.enumerated().map { ($1.number, $0) }) { first, _ in first }
}

// The windows the window server knows, in no order, also while the app does not answer: the ordinary ones (layer 0) or those on these layers.
func serverWindows(layers: Range<Int> = 0..<1) -> [ServerWindow] {
  let all = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
  return all.compactMap { info in
    guard let layer = info[kCGWindowLayer as String] as? Int, layers.contains(layer),
      let id = info[kCGWindowNumber as String] as? CGWindowID,
      let pid = info[kCGWindowOwnerPID as String] as? pid_t,
      let box = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: box as CFDictionary),
      frame.width > 1, frame.height > 1
    else { return nil }
    return ServerWindow(id: id, pid: pid, frame: PeekingWindow.home(of: id).map { CGRect(origin: $0, size: frame.size) } ?? frame, onScreen: info[kCGWindowIsOnscreen as String] as? Bool == true,
                        named: !((info[kCGWindowName as String] as? String) ?? "").isEmpty)
  }
}

private func axWindowsById(_ pid: pid_t) -> [CGWindowID: AXUIElement] {
  var found: [CGWindowID: AXUIElement] = [:]
  for window in windows(of: AXUIElementCreateApplication(pid)) {
    if let number = windowNumber(of: window) { found[number] = window }
  }
  return found
}

// The app's windows as Accessibility lists them, by window id, each with its place in that list, which is the
// window number get_window_state and screenshot take.
private func axWindowsWithIndex(_ pid: pid_t, otherSpaces: OtherSpaces.Snapshot? = nil) -> [CGWindowID: (element: AXUIElement, index: Int)] {
  var found: [CGWindowID: (element: AXUIElement, index: Int)] = [:]
  for (index, window) in windows(of: AXUIElementCreateApplication(pid), otherSpaces: otherSpaces).enumerated() {
    if let number = windowNumber(of: window) { found[number] = (window, index) }
  }
  return found
}

private let windowListAttributeNames = [kAXTitleAttribute, kAXMinimizedAttribute, "AXFullScreen", "AXModal"]

private func hasSheetChild(_ window: AXUIElement) -> Bool {
  ((attribute(window, kAXChildrenAttribute) as? [AXUIElement]) ?? []).contains {
    stringAttribute($0, kAXRoleAttribute) == "AXSheet"
  }
}

// Every app's windows, or one app's. Titles and what can be done come only for apps agents may use; for the
// others, an agent sees that a window is there and where, never what it shows.
func listWindows(params: JSON, session: AgentSession? = nil) throws -> JSON {
  let locked = isScreenLocked()
  let only = try (params["app"] as? String).map { try resolve($0) }
  let apps = onMain { Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a }) }
  let allDisplays = displays()
  let trusted = AXIsProcessTrusted()
  let namesKnown = CGPreflightScreenCaptureAccess()
  let accessSettings = Preferences.readAccessSettings()
  // Capture the server-window inventory once in its original order for OtherSpaces before sorting front-to-back.
  let rawServerWindows = serverWindows()
  let otherSpaces = OtherSpaces.Snapshot(windows: rawServerWindows)
  // Per-PID identity, authorization, and Accessibility windows asked for once per process.
  var perPid: [pid_t: (app: AppIdentity, access: AppAccess, readable: Bool)] = [:]
  var enriched: [pid_t: [CGWindowID: (element: AXUIElement, index: Int)]] = [:]
  var entries: [JSON] = []
  // Front to back, and then those that do not show.
  let places = placesOnScreen()
  for window in rawServerWindows.sorted(by: { places[$0.id, default: .max] < places[$1.id, default: .max] }) {
    guard let running = apps[window.pid], running.activationPolicy != .prohibited else { continue }
    if let only, window.pid != only.pid { continue }
    let info: (app: AppIdentity, access: AppAccess, readable: Bool)
    if let cached = perPid[window.pid] {
      info = cached
    } else {
      let app = identity(of: running)
      let access = AccessGate.access(app, settings: accessSettings)
      // Accessibility is asked only about apps agents may use, and only for a process the kernel identifies, so an app
      // that is not allowed is never sent a request, nor holds up the list by not answering one.
      let readable = access == .allowed && app.processStart != nil && trusted && !locked && accessibilityCovers(app.bundleId)
      info = (app, access, readable)
      perPid[window.pid] = info
    }
    let (app, access, readable) = info
    if readable, enriched[window.pid] == nil { enriched[window.pid] = axWindowsWithIndex(window.pid, otherSpaces: otherSpaces) }
    let known = readable ? enriched[window.pid]?[window.id] : nil
    // Apps keep windows that are no documents (toolbars, tab bars, offscreen buffers). One that is not drawn now
    // counts only when it has a name (a window on another Space has one), when Accessibility lists it, or, without
    // Screen Recording to tell, when it is large enough to be a document.
    if !window.onScreen, namesKnown ? !window.named : window.frame.height < 60, known == nil { continue }
    var entry: JSON = [
      "id": Int(window.id), "app": app.name, "bundle_id": app.bundleId,
      "frame": window.frame.json, "on_screen": window.onScreen,
      "app_hidden": running.isHidden,
    ]
    entry["front_index"] = places[window.id]
    if access != .allowed { entry["access"] = access.rawValue }
    if let display = displayContaining(window.frame, in: allDisplays) { entry["display"] = Int(display.id) }
    // Window details only for the process the access was decided for.
    if readable {
      if let (element, index) = known {
        let attrs = ElementAttributes(of: element, names: windowListAttributeNames)
        let minimized = attrs.bool(kAXMinimizedAttribute) ?? false
        entry["title"] = clamped(attrs.string(kAXTitleAttribute) ?? "")
        entry["minimized"] = minimized
        entry["fullscreen"] = attrs.bool("AXFullScreen") ?? false
        entry["modal"] = (attrs.bool("AXModal") ?? false) || hasSheetChild(element)
        entry["movable"] = isSettable(element, kAXPositionAttribute)
        entry["resizable"] = isSettable(element, kAXSizeAttribute)
        // The app's own number for it, as get_window_state and screenshot take it.
        entry["window"] = index
        // Not minimized, not hidden, yet not drawn: most likely on another Space.
        entry["space"] = window.onScreen ? "current" : (minimized || running.isHidden ? "unknown" : "other")
      } else {
        // Accessibility sees only the current Space's windows, so one it does not list is elsewhere or not a document window.
        entry["space"] = window.onScreen ? "current" : "unknown"
      }
    } else {
      entry["space"] = window.onScreen ? "current" : "unknown"
    }
    entries.append(entry)
  }
  // Titles read before a lock that came while the list was made would show after it: such a list is made again from
  // the window server alone.
  if !locked, isScreenLocked() { return try listWindows(params: params, session: session) }
  var result: JSON = ["displays": allDisplays.map(describe), "windows": entries, "screen_locked": locked]
  if let front = onMain({ NSWorkspace.shared.frontmostApplication }) { result["front_app"] = front.localizedName ?? front.bundleIdentifier ?? "" }
  let dialogs = recordSystemDialogs(systemDialogs(), in: session)
  if !dialogs.isEmpty { result["system_dialogs"] = dialogs }
  if locked { result["note"] = "The screen is locked, so windows come from the window server only: no titles or states." }
  return result
}

// MARK: Finding one window

// By the id from list_windows, checked against the app that owns it, or by the app's own window number.
func targetWindow(app: AppIdentity, params: JSON) throws -> AXUIElement {
  let application = try applicationElement(app)
  if let given = params["id"] as? Int {
    guard let id = CGWindowID(exactly: given) else { throw HelperError(code: "invalid_request", message: "id is a window id from list_windows.") }
    if let element = axWindowsById(app.pid)[id] { return element }
    let owner = serverWindows().first { $0.id == id }
    if let owner, owner.pid != app.pid {
      throw HelperError(code: "stale_window", message: "Window \(id) belongs to another app. List the windows again.")
    }
    throw HelperError(code: "window_not_found", message: owner == nil
      ? "There is no window \(id) any more. List the windows again."
      : "Window \(id) is not reachable now, for example because it is on another Space. Switch to its Space, or work with a window on this one.")
  }
  return try selectWindow(application, params: params)
}

private func reference(_ window: AXUIElement) -> JSON {
  var entry: JSON = [:]
  if let number = windowNumber(of: window) { entry["id"] = Int(number) }
  if let title = stringAttribute(window, kAXTitleAttribute) { entry["title"] = clamped(title) }
  return entry
}

// MARK: Changing a window

func axValue(_ point: CGPoint) -> AXValue {
  var value = point
  return AXValueCreate(.cgPoint, &value)!
}

private func axValue(_ size: CGSize) -> AXValue {
  var value = size
  return AXValueCreate(.cgSize, &value)!
}

private func nearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
  abs(a.minX - b.minX) <= frameTolerance && abs(a.minY - b.minY) <= frameTolerance
    && abs(a.width - b.width) <= frameTolerance && abs(a.height - b.height) <= frameTolerance
}

// Where a layout puts a window on a display's visible area.
func layoutFrame(_ name: String, current: CGRect, on area: CGRect) throws -> CGRect {
  let x = area.minX, y = area.minY, w = area.width, h = area.height
  switch name {
  case "maximize": return area
  case "center":
    let width = min(current.width, w), height = min(current.height, h)
    return CGRect(x: x + (w - width) / 2, y: y + (h - height) / 2, width: width, height: height)
  case "left_half": return CGRect(x: x, y: y, width: w / 2, height: h)
  case "right_half": return CGRect(x: x + w / 2, y: y, width: w / 2, height: h)
  case "top_half": return CGRect(x: x, y: y, width: w, height: h / 2)
  case "bottom_half": return CGRect(x: x, y: y + h / 2, width: w, height: h / 2)
  case "top_left": return CGRect(x: x, y: y, width: w / 2, height: h / 2)
  case "top_right": return CGRect(x: x + w / 2, y: y, width: w / 2, height: h / 2)
  case "bottom_left": return CGRect(x: x, y: y + h / 2, width: w / 2, height: h / 2)
  case "bottom_right": return CGRect(x: x + w / 2, y: y + h / 2, width: w / 2, height: h / 2)
  case "left_third": return CGRect(x: x, y: y, width: w / 3, height: h)
  case "center_third": return CGRect(x: x + w / 3, y: y, width: w / 3, height: h)
  case "right_third": return CGRect(x: x + 2 * w / 3, y: y, width: w / 3, height: h)
  case "left_two_thirds": return CGRect(x: x, y: y, width: 2 * w / 3, height: h)
  case "right_two_thirds": return CGRect(x: x + w / 3, y: y, width: 2 * w / 3, height: h)
  default: throw HelperError(code: "invalid_request", message: "Unknown layout \(name).")
  }
}

private func targetDisplay(_ choice: Any?, current: CGRect) throws -> Display {
  let all = displays()
  guard let here = displayContaining(current, in: all) ?? all.first else {
    throw HelperError(code: "action_failed", message: "No display was found.")
  }
  switch choice {
  case nil: return here
  case let text as String where text == "next" || text == "previous":
    guard let index = all.firstIndex(where: { $0.id == here.id }) else { return here }
    return all[(index + (text == "next" ? 1 : all.count - 1)) % all.count]
  case let number as Int:
    guard let id = CGDirectDisplayID(exactly: number), let display = all.first(where: { $0.id == id }) else {
      throw HelperError(code: "invalid_request", message: "There is no display \(number). list_windows lists them.")
    }
    return display
  default:
    throw HelperError(code: "invalid_request", message: "display is a display id from list_windows, next or previous.")
  }
}

// Position, then size, then position again: an app may refuse a size that does not fit where the window is, or
// move the window while it resizes. Then read back until the frame holds still.
private func setFrame(_ window: AXUIElement, to target: CGRect) throws -> JSON {
  guard isSettable(window, kAXPositionAttribute) || isSettable(window, kAXSizeAttribute) else {
    throw HelperError(code: "not_settable", message: "This window cannot be moved or resized.")
  }
  let before = frame(of: window)
  var refused: AXError?
  let write = { (name: String, value: AXValue?) throws in
    guard isSettable(window, name), let value else { return }
    let outcome = try setAXAttribute(window, name, value)
    if outcome != .success, refused == nil { refused = outcome }
  }
  try write(kAXPositionAttribute, axValue(target.origin))
  try write(kAXSizeAttribute, axValue(target.size))
  try write(kAXPositionAttribute, axValue(target.origin))
  var after = frame(of: window)
  let started = Date()
  while Date().timeIntervalSince(started) < settleSeconds {
    sleep(seconds: 0.1)
    let now = frame(of: window)
    if let now, let previous = after, nearlyEqual(now, previous) { after = now; break }
    after = now
  }
  guard let after else { throw HelperError(code: "outcome_unknown", message: "The window's frame cannot be read back. Read the state before trying again.") }
  return try frameReport(requested: target, before: before, after: after, refused: refused)
}

// What a move or resize did, from the frame read back. A write the window refused is an error when nothing moved,
// and is named when the window moved only part of the way, so it never reads as the app's own placement.
func frameReport(requested target: CGRect, before: CGRect?, after: CGRect, refused: AXError?) throws -> JSON {
  let reached = nearlyEqual(after, target)
  if !reached, let refused, let before, nearlyEqual(after, before) { throw axFailure(refused, "moving or resizing the window") }
  var result: JSON = ["delivery": "accessibility", "requested": target.json, "frame": after.json, "verified": reached]
  if let before { result["before"] = before.json }
  if !reached {
    let moved = abs(after.minX - target.minX) <= frameTolerance && abs(after.minY - target.minY) <= frameTolerance
    result["adjusted"] = if let refused {
      "the window refused part of the change (AX error \(refused.rawValue))"
    } else if moved {
      "size: the app keeps the window within its own minimum or maximum"
    } else {
      "the app placed the window elsewhere"
    }
    // Which stops a plan. A window in its place that keeps its own size does not.
    if refused != nil || !moved { result["note"] = "The window is not where it was asked to be. Look at its frame before using points in it." }
  }
  return result
}

// A yes-or-no state of a window after it was set, read back once the wait is over. A refused write fails unless the
// window reached the state anyway, and a state that cannot be read back is unknown, never taken for false.
func windowFlagReport(_ key: String, wanted: Bool, value: Bool?, written: AXError, doing: String) throws -> JSON {
  if value == wanted { return ["delivery": "accessibility", key: wanted, "verified": true] }
  if written != .success { throw axFailure(written, doing) }
  guard let value else {
    throw HelperError(code: "outcome_unknown", message: "The window's \(key) state cannot be read back, so it is unknown whether it changed. Read the state before trying again.")
  }
  return ["delivery": "accessibility", key: value, "verified": false, "note": "The app took the call and the window stayed as it was. Look at it before going on."]
}

private func waitFor(_ check: () -> Bool, seconds: Double) -> Bool {
  let started = Date()
  while Date().timeIntervalSince(started) < seconds {
    if check() { return true }
    sleep(seconds: 0.1)
  }
  return check()
}

// The frame set_window asks for, refused unless every value is a plausible screen coordinate in points.
func requestedFrame(_ value: Any?) throws -> CGRect {
  // A JSON true or false arrives as a number too, and is no coordinate.
  func coordinate(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number.doubleValue
  }
  guard let box = value as? JSON, let x = coordinate(box["x"]), let y = coordinate(box["y"]),
    let width = coordinate(box["width"]), let height = coordinate(box["height"]),
    width > 0, height > 0, isPlausibleGeometry(CGRect(x: x, y: y, width: width, height: height))
  else {
    throw HelperError(code: "invalid_request",
                      message: "frame takes x, y, width and height in points, with a positive width and height and no value beyond \(Int(maxScreenCoordinate)).")
  }
  return CGRect(x: x, y: y, width: width, height: height)
}

// The one change a call asks for.
func windowChange(_ params: JSON) throws -> String {
  let changes = ["frame", "layout", "minimized", "fullscreen", "state"].filter { params[$0] != nil }
  guard changes.count == 1 else {
    throw HelperError(code: "invalid_request", message: "Give exactly one of frame, layout, minimized, fullscreen or state.")
  }
  return changes[0]
}

// One change per call. Bringing a window back from the Dock or into full screen puts it in front, so those need
// the caller's foreground consent. After the first the app the user was in gets the focus back; full screen stays in
// view, since that is what was asked for.
func setWindow(app: AppIdentity, params: JSON) throws -> JSON {
  let change = try windowChange(params)
  PeekingWindow.putBack(app.bundleId)
  if change == "state" { return try setAppState(app: app, params: params) }
  let window = try targetWindow(app: app, params: params)
  let foreground = params["foreground"] as? Bool == true
  var result: JSON
  switch change {
  case "frame":
    let target = try requestedFrame(params["frame"])
    guard displays().contains(where: { $0.frame.intersects(target) }) else {
      throw HelperError(code: "invalid_request", message: "That frame lies on no display. list_windows lists the displays.")
    }
    result = try setFrame(window, to: target)
  case "layout":
    let name = try string(params, "layout")
    guard let current = frame(of: window) else { throw HelperError(code: "action_failed", message: "The window has no frame.") }
    let display = try targetDisplay(params["display"], current: current)
    result = try setFrame(window, to: try layoutFrame(name, current: current, on: display.visible))
    result["display"] = Int(display.id)
  case "minimized":
    let wanted = params["minimized"] as? Bool == true
    if !wanted, !foreground {
      throw HelperError(code: "needs_foreground", message: "Bringing a window back from the Dock puts it in front of the user's work. Pass foreground: true to do it anyway, and tell the user.")
    }
    guard isSettable(window, kAXMinimizedAttribute) else { throw HelperError(code: "not_settable", message: "This window cannot be minimized.") }
    let view = UsersView.now()
    func write() throws -> AXError {
      let written = try setAXAttribute(window, kAXMinimizedAttribute, wanted as CFBoolean)
      _ = waitFor({ optionalBoolAttribute(window, kAXMinimizedAttribute) == wanted }, seconds: settleSeconds)
      return written
    }
    let written = try wanted ? putAwayUnseen(window, of: app, write) : write()
    let value = optionalBoolAttribute(window, kAXMinimizedAttribute)
    // Before the report, which may fail: the window may have come forward either way.
    let focusReturned = !wanted && view.restore(from: app.pid)
    result = try windowFlagReport("minimized", wanted: wanted, value: value, written: written, doing: wanted ? "minimizing the window" : "bringing the window back")
    if focusReturned { result["focus_returned"] = true }
  default:
    let wanted = params["fullscreen"] as? Bool == true
    guard foreground else {
      throw HelperError(code: "needs_foreground", message: "Full screen moves the window to a Space of its own and switches to it. Pass foreground: true to do it anyway, and tell the user.")
    }
    guard isSettable(window, "AXFullScreen") else { throw HelperError(code: "not_settable", message: "This window has no full screen.") }
    let number = windowNumber(of: window), before = number.flatMap(shownWindow)?.frame, isNew = optionalBoolAttribute(window, "AXFullScreen") != wanted
    let written = try setAXAttribute(window, "AXFullScreen", wanted as CFBoolean)
    _ = waitFor({ optionalBoolAttribute(window, "AXFullScreen") == wanted }, seconds: 3)
    let hasArrived = if written == .success, isNew { number.map { waitUntilArrived($0, from: before) } ?? false } else { true }
    result = try windowFlagReport("fullscreen", wanted: wanted, value: optionalBoolAttribute(window, "AXFullScreen"), written: written,
                                  doing: wanted ? "entering full screen" : "leaving full screen")
    if result["verified"] as? Bool != true {
      result["note"] = "The app took the call and says that its window is \(wanted ? "not" : "still") in full screen. Look at a screenshot before going on."
    } else if !hasArrived {
      (result["verified"], result["note"]) = (false, "The app says that it is done, but the window was not seen in its new size. Look at a screenshot before going on.")
    }
  }
  result["window"] = reference(window)
  return result
}

private let restSeconds = 0.15
private let mostRestSeconds = 2.5
private let animationSeconds = 1.5

private func shownWindow(_ number: CGWindowID) -> ServerWindow? { serverWindows().first { $0.id == number && $0.onScreen } }

// The window says that it is in full screen as macOS begins to move it there. Another one stands in for it during the
// animation of half a second, and what is asked of it meanwhile goes wrong. It is over when the window itself shows in its
// new size, or after that time in the same one, as a window that filled the display before.
private func waitUntilArrived(_ number: CGWindowID, from before: CGRect?) -> Bool {
  let started = Date(), deadline = Date().addingTimeInterval(mostRestSeconds)
  var last: CGRect?, since = Date()
  while Date() < deadline, currentConnection()?.stopCause == nil {
    let now = shownWindow(number)?.frame
    if now != last { (last, since) = (now, Date()) }
    if now != nil, now != before || Date().timeIntervalSince(started) >= animationSeconds, Date().timeIntervalSince(since) >= restSeconds { return true }
    sleep(seconds: 0.03)
  }
  return false
}

// The way of a window into the Dock runs over the windows of the user. An app that is hidden meanwhile shows nothing of it
// (AppKit, WebKit and Electron 44, macOS 27.3.1). Not where the app has other windows to see, which would go away and come back.
private func putAwayUnseen(_ window: AXUIElement, of app: AppIdentity, _ write: () throws -> AXError) throws -> AXError {
  // A video in a small window of its own floats above the ordinary ones.
  let shown = serverWindows(layers: 0..<Int(CGWindowLevelForKey(.mainMenuWindow))).filter { $0.pid == app.pid && $0.onScreen }.map(\.id)
  guard let running = NSRunningApplication(processIdentifier: app.pid), shown == [windowNumber(of: window)].compactMap({ $0 }),
        onMain({ !running.isHidden && !running.isActive }) else { return try write() }
  try beginEffect()
  _ = onMain { running.hide() }
  // One that does not hide in time goes there in sight, and is shown again should it hide later.
  _ = waitFor({ onMain { running.isHidden } }, seconds: settleSeconds)
  let written = Result { try write() }
  let isInSight = optionalBoolAttribute(window, kAXMinimizedAttribute) != true && onMain { running.isHidden }
  if isInSight { UsersView.showBehind(running) } else { _ = onMain { running.unhide() } }
  guard waitFor({ onMain { !running.isHidden } }, seconds: settleSeconds) else {
    throw HelperError(code: "outcome_unknown", message: "\(app.name) was hidden to put its window into the Dock, and did not show again. Show it with set_window and state: shown.")
  }
  return try written.get()
}

// MARK: Apps

// Hiding and showing go through the app, so they work without its windows; showing never brings it forward.
private func setAppState(app: AppIdentity, params: JSON) throws -> JSON {
  let state = try string(params, "state")
  guard let running = try runningApplication(app) else {
    throw HelperError(code: "app_not_found", message: "\(app.name) is no longer running.")
  }
  let hide: Bool
  switch state {
  case "hidden": hide = true
  case "shown": hide = false
  default: throw HelperError(code: "invalid_request", message: "state is hidden or shown.")
  }
  let view = UsersView.now()
  try beginEffect()
  if hide { _ = onMain { running.hide() } } else { ShownForRequest.show(running) }
  let reached = waitFor({ onMain { running.isHidden } == hide }, seconds: settleSeconds)
  var result: JSON = ["delivery": "app", "hidden": onMain { running.isHidden }, "verified": reached]
  if !reached { result["note"] = "The app did not \(hide ? "hide" : "show") in time. Look at it before going on." }
  if !hide, view.restore(from: app.pid) { result["focus_returned"] = true }
  return result
}

// MARK: Closing

// What is known of a window after its close button was pressed.
struct WindowAfterClose {
  var wasOnScreen: Bool
  var inWindowServer: Bool
  var onScreen: Bool
  // Whether the app still lists it among its windows, or for one on another Space whether it still is on any; nil when
  // that cannot be read.
  var inAccessibility: Bool?
  var minimized: Bool
  var appHidden: Bool
}

// Many apps keep a closed window in the window server, hidden, so leaving the window server is not the only sign.
// A window the app no longer lists has closed: the app lists its minimized windows and those of the current Space,
// where the window was when it was pressed. A window that was drawn and no longer is has closed too, unless it was
// minimized meanwhile. An app hidden meanwhile stops drawing its windows, so then only the window server counts.
func windowHasClosed(_ window: WindowAfterClose) -> Bool {
  if !window.inWindowServer { return true }
  if window.appHidden { return false }
  if window.inAccessibility == false { return true }
  return window.wasOnScreen && !window.onScreen && !window.minimized
}

// A window closes through its close button; an app quits as if the user chose Quit. Either may stop to ask about
// unsaved work, which the agent then reads; nothing is ever forced.
func requireOneThingToClose(_ params: JSON) throws {
  guard params["quit"] as? Bool != true || (params["window"] == nil && params["id"] == nil) else {
    throw HelperError(code: "invalid_request", message: "Give a window, or quit: true, not both.")
  }
}

func closeWindowOrApp(app: AppIdentity, params: JSON) throws -> JSON {
  try requireOneThingToClose(params)
  PeekingWindow.putBack(app.bundleId)
  if params["quit"] as? Bool == true {
    guard let running = try runningApplication(app) else {
      return ["delivery": "app", "quit": true, "verified": true]
    }
    try beginEffect()
    _ = onMain { running.terminate() }
    if waitFor({ onMain { running.isTerminated } }, seconds: quitSeconds) {
      return ["delivery": "app", "quit": true, "verified": true]
    }
    throw HelperError(code: "outcome_unknown", message: "\(app.name) has not quit; it may be asking about unsaved work. Read its windows before trying again.")
  }
  let window = try targetWindow(app: app, params: params)
  let number = windowNumber(of: window)
  guard let button = elementAttribute(window, kAXCloseButtonAttribute) else {
    throw HelperError(code: "not_settable", message: "This window has no close button.")
  }
  let reference = reference(window)
  let wasOnScreen = number.map { id in serverWindows().contains { $0.id == id && $0.onScreen } } ?? false
  let application = try applicationElement(app)
  // The app does not list a window on another Space, so that it is missing there says nothing.
  let wasListed = (attribute(application, kAXWindowsAttribute) as? [AXUIElement])?.contains { CFEqual($0, window) } == true
  let outcome = try performAXAction(button, kAXPressAction)
  guard outcome == .success else { throw axFailure(outcome, "pressing the close button") }
  let gone = waitFor({
    guard let id = number else { return false }
    let server = serverWindows().first { $0.id == id }
    // While the screen is locked, or when the app does not answer, its window list says nothing.
    let listed = isScreenLocked() ? nil : (attribute(application, kAXWindowsAttribute) as? [AXUIElement])
    let running = onMain { NSRunningApplication(processIdentifier: app.pid) }
    return windowHasClosed(WindowAfterClose(
      wasOnScreen: wasOnScreen, inWindowServer: server != nil, onScreen: server?.onScreen == true,
      inAccessibility: wasListed ? listed.map { $0.contains { CFEqual($0, window) } } : OtherSpaces.isOnSpace(id),
      minimized: boolAttribute(window, kAXMinimizedAttribute), appHidden: running?.isHidden == true))
  }, seconds: closeSeconds)
  if gone { return ["delivery": "accessibility", "closed": reference, "verified": true] }
  if hasModal(window) {
    throw HelperError(code: "outcome_unknown", message: "The window asks about unsaved work instead of closing. Read it with get_window_state and answer, or tell the user.")
  }
  throw HelperError(code: "outcome_unknown", message: "The window has not closed. Read the state before trying again.")
}
