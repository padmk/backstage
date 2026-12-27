// Windows while the screen is locked, unless the user turned it off in the Backstage window. macOS keeps windows
// out of the accessibility tree and ScreenCaptureKit then, but the window server still lists them, a private
// SkyLight call still captures them, and pointer and key events posted to the app still reach them. So an agent
// works by the text in the pictures (LockedText.swift) and by coordinates, without elements. Nothing here unlocks the
// Mac or wakes the displays.

import AppKit
import Synchronization

private typealias CaptureWindowList = @convention(c) (Int32, UnsafeMutablePointer<CGWindowID>, Int32, UInt32) -> Unmanaged<CFArray>?

private let captureWindowList = lookUp("SLSHWCaptureWindowList", as: CaptureWindowList.self, in: skyLight)
var lockedCaptureAvailable: Bool { mainConnection != nil && captureWindowList != nil }

// Only the window itself, at its full resolution.
private let captureOptions: UInt32 = 0x800 | 0x200

struct LockedWindow {
  let number: CGWindowID
  let title: String
  let bounds: CGRect
  // The window that takes the input when this one only draws it, such as the glass around a sheet.
  var content: (number: CGWindowID, origin: CGPoint)?

  var inputNumber: CGWindowID { content?.number ?? number }
  var target: PointerTarget { PointerTarget(window: inputNumber, origin: content?.origin ?? bounds.origin) }

  // While the screen is locked the window server draws a sheet through a larger glass window centered on it, and lists
  // the sheet itself as not on screen. A click addressed to the glass goes nowhere (macOS 27.2: a 260x96 sheet in a
  // 410x246 glass window).
  func isGlass(around other: LockedWindow) -> Bool {
    let margin = other.bounds.minX - bounds.minX
    return title.isEmpty && margin > 0 && bounds.insetBy(dx: margin, dy: margin) == other.bounds
  }
}

// A captured window is drawn into a bitmap of one pixel per point, so a window larger than this on either side, which
// no display shows, is not captured.
private let maxLockedWindowSide: CGFloat = 16384
// An app that has just started has no window yet, or one that is not drawn.
private let windowAppearsSeconds = 1.0
private let showPollSeconds = 0.02

// The app's ordinary windows that were on screen when the screen locked, front to back.
func lockedWindows(pid: pid_t) -> [LockedWindow] {
  let all = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
  let places = placesOnScreen()
  return lockedWindows(in: all, pid: pid).sorted { places[$0.number, default: .max] < places[$1.number, default: .max] }
}

func lockedWindows(in all: [[String: Any]], pid: pid_t) -> [LockedWindow] {
  let unseen = all.compactMap { lockedWindow($0, pid: pid, onScreen: false) }
  return all.compactMap { info in
    guard var window = lockedWindow(info, pid: pid) else { return nil }
    if let content = unseen.first(where: { window.isGlass(around: $0) }) { window.content = (content.number, content.bounds.origin) }
    return window
  }
}

// One window of the window server's list, when it is an ordinary window of the app on screen with a size that can be
// captured. The window server reports the bounds itself; one beyond any screen counts as none.
func lockedWindow(_ info: [String: Any], pid: pid_t, onScreen: Bool = true) -> LockedWindow? {
  guard info[kCGWindowOwnerPID as String] as? pid_t == pid, info[kCGWindowLayer as String] as? Int == 0,
    (info[kCGWindowIsOnscreen as String] as? Bool ?? false) == onScreen,
    let number = info[kCGWindowNumber as String] as? CGWindowID,
    let box = info[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: box as CFDictionary),
    isPlausibleGeometry(bounds), bounds.width > 1, bounds.height > 1,
    bounds.width <= maxLockedWindowSide, bounds.height <= maxLockedWindowSide
  else { return nil }
  return LockedWindow(number: number, title: info[kCGWindowName as String] as? String ?? "", bounds: bounds)
}

// Whether agents may work in windows now although the screen is locked.
func worksInLockedWindows() -> Bool { isScreenLocked() && Preferences.worksInWindowsWhileLocked }

// The window server lists the windows of a hidden app as not on screen, with others it never shows, such as a closed
// sheet. So while the screen is locked and no one sees it, a hidden app is shown for as long as a request works in it.
// On an unlocked screen the same goes for what a hidden app cannot do (see HiddenApps.swift).
final class ShownForRequest: Sendable {
  // How many requests work in each app shown this way. Used on the main thread only, together with what it decides, so an
  // app shown for good is never hidden by a request that ends at that moment.
  // Of the process that has the number now.
  private static let uses = Mutex<[pid_t: (start: ProcessStart?, count: Int, startedHidden: Bool)]>([:])
  private let identity: AppIdentity
  private var pid: pid_t { identity.pid }
  private let isUsing = Mutex(false)
  // Shown for an action, which an unlocked screen does not end.
  private let isForAction = Mutex(false)

  init(_ app: AppIdentity) { identity = app }

  // Asked before each action. An app Backstage started stays shown from then on, behind the user's windows, so it does not
  // come and go with every press; one the user hid is hidden again after the request, and keeps the sheet.
  func beginForAction(_ tool: String, app: AppIdentity) {
    guard let running = NSRunningApplication(processIdentifier: pid), onMain({ running.isHidden }), needsShownApp(tool, app: app) else { return }
    if StartedHidden.has(pid) {
      showToStay(running)
    } else {
      isForAction.withLock { $0 = true }
      show(running)
    }
  }

  private func showToStay(_ running: NSRunningApplication) {
    Self.show(running)
    waitUntilShown()
  }

  // No window of a hidden app becomes the key one. Whether the app shows now; one the user hid stays as it is.
  static func showForKeyWindow(_ app: AppIdentity) -> Bool {
    guard let running = NSRunningApplication(processIdentifier: app.pid), onMain({ running.isHidden }) else { return true }
    guard StartedHidden.has(app.pid) else { return false }
    ShownForRequest(app).showToStay(running)
    return true
  }

  // Asked before each action too, since the screen can lock while a plan runs.
  func begin() {
    guard worksInLockedWindows(), let app = NSRunningApplication(processIdentifier: pid) else { return }
    show(app)
  }

  private func show(_ app: NSRunningApplication) {
    isUsing.withLock { isUsing in
      guard !isUsing else { return }
      isUsing = onMain {
        Self.uses.withLock { uses in
          let use = uses[self.pid].flatMap { $0.start == self.identity.processStart ? $0 : nil }
          guard use != nil || app.isHidden else { return false }
          uses[self.pid] = (self.identity.processStart, (use?.count ?? 0) + 1, use?.startedHidden ?? StartedHidden.has(self.pid))
          return true
        }
      }
    }
    guard isUsing.withLock({ $0 }), onMain({ app.isHidden }) else { return }
    UsersView.showBehind(app)
    waitUntilShown()
  }

  private func waitUntilShown() {
    let deadline = Date().addingTimeInterval(windowAppearsSeconds)
    while lockedWindows(pid: pid).isEmpty, Date() < deadline { sleep(seconds: showPollSeconds) }
  }

  // Someone who unlocks the screen finds the app hidden, as they left it.
  func endIfUnlocked() {
    if !isScreenLocked(), !isForAction.withLock({ $0 }) { end() }
  }

  // An agent showed the app for good, so no request hides it again when it ends.
  static func show(_ app: NSRunningApplication) {
    let isOurs = StartedHidden.forget(app.processIdentifier)
    onMain {
      uses.withLock { $0[app.processIdentifier] = nil }
    }
    UsersView.showBehind(app, stays: isOurs)
  }

  // Unless the user came back and went to the app.
  func end() {
    guard isUsing.withLock({ isUsing in defer { isUsing = false }; return isUsing }) else { return }
    // try?: an app that ended needs no hiding, and its pid may be another one's by now.
    let running = try? runningApplication(identity)
    onMain {
      let startedHidden = Self.uses.withLock { uses -> Bool? in
        // Shown for good meanwhile.
        guard let use = uses[self.pid], use.start == self.identity.processStart else { return nil }
        uses[self.pid] = use.count > 1 ? (use.start, use.count - 1, use.startedHidden) : nil
        return use.count <= 1 ? use.startedHidden : nil
      }
      guard let startedHidden, let running, !running.isActive else { return }
      running.hide()
      // Showing it for the request made it count as one the user has shown.
      if startedHidden { StartedHidden.add(self.pid) }
    }
  }
}

// The requests that work on a locked screen when the user allows it: those that need no element, since a picture can
// show where to act.
func worksOnLockedWindows(_ method: String, params: JSON) -> Bool {
  guard Preferences.worksInWindowsWhileLocked else { return false }
  func hasName(_ prefix: String = "") -> Bool { params["\(prefix)element"] == nil && params["\(prefix)role"] == nil && params["\(prefix)name"] is String }
  func hasPoint(_ prefix: String = "") -> Bool { params["\(prefix)element"] == nil && params["\(prefix)x"] != nil && params["\(prefix)y"] != nil }
  switch method {
  case "screenshot", "press_key": return true
  case "get_window_state": return params["root"] == nil && params["menu_bar"] as? Bool != true && params["menu_extras"] as? Bool != true
  case "press": return params["menu"] != nil || params["shortcut"] != nil || (hasName() && params["action"] == nil && params["foreground"] as? Bool != true)
  case "click_at": return (hasName() || hasPoint()) && params["foreground"] as? Bool != true
  case "scroll": return hasName()
  case "drag": return ["from_", "to_"].allSatisfy { hasName($0) || hasPoint($0) }
  // Where a field is cannot be told from its label, nor which window has the focus.
  case "type_text": return ["element", "name", "role", "near", "window"].allSatisfy { params[$0] == nil }
  default: return false
  }
}

// One request on a locked window. An action reports what its windows show afterwards.
func lockedWindowRequest(_ method: String, app: AppIdentity, params: JSON, session: AgentSession) throws -> JSON {
  let shown = ShownForRequest(app)
  shown.begin()
  defer { shown.end() }
  switch method {
  case "screenshot":
    let window = try lockedWindow(app: app, params: params)
    let image = try lockedImage(of: window)
    let reply = try pictureReply(image, title: window.title)
    return params["text"] as? Bool == true ? addingRecognizedText(to: reply, image: image) : reply
  case "get_window_state":
    return try lockedWindowState(app: app, params: params)
  default:
    let before = LockedLook(app: app, params: params)
    let reply = try lockedAction(method, app: app, params: params, session: session)
    return try actionReport(reply, state: lockedChange(app: app, session: session, since: before))
  }
}

// Why the pictures of the windows may not be used any longer. Finding a name takes up to 30 s, in which the user may
// exclude the app or come back and unlock the screen, and then the app is theirs again.
func requireStillLocked(_ app: AppIdentity, session: AgentSession) throws {
  try currentConnection()?.throwIfStopped()
  try AccessGate.require(app, session: session)
  try requireSameProcess(app)
  guard worksInLockedWindows() else {
    throw HelperError(code: "stale_element", message: "The screen was unlocked, or work in windows while it is locked was turned off, since the window's picture was read. Read the window again.")
  }
}

// Runs one action without looking at its effect, which the caller does once for one action or a plan.
func lockedAction(_ method: String, app: AppIdentity, params: JSON, session: AgentSession) throws -> JSON {
  try performLocked(method, app: app, params: params, session: session)
}

private func performLocked(_ method: String, app: AppIdentity, params: JSON, session: AgentSession) throws -> JSON {
  let check = { try requireStillLocked(app, session: session) }
  session.lock.withLock { session.writtenFields[app.pid] = nil }
  switch method {
  case "press" where params["menu"] != nil || params["shortcut"] != nil:
    return try runMenuCommand(app: app, params: params, beforeRunning: check)
  case "press", "click_at":
    let style = try ClickStyle.parse(button: params["button"] as? String, modifiers: params["modifiers"] as? [String] ?? [])
    let place = try lockedPlace(app: app, params: params, session: session)
    try check()
    try place.requireUnchanged(app: app)
    try makeKey(place.window, app: app)
    // A dialog drops clicks while its app is not active. For as long as the click takes, the app is told that it is;
    // nobody's focus is on a locked screen.
    try withLocalActivation(window: place.window.inputNumber, app: app) {
      // Both again, since getting here took a moment, in which the user may have unlocked the screen.
      try place.requireUnchanged(app: app)
      try postClick(at: place.onScreen, target: place.target, app: app, count: params["count"] as? Int ?? 1, style: style, check: check)
    }
    return posted(place.matched, in: place.window, of: app, session: session)
  case "scroll":
    let direction = try string(params, "direction")
    guard ["up", "down"].contains(direction) else {
      throw HelperError(code: "screen_locked", message: "While the screen is locked, scroll goes only up and down.")
    }
    let pages = min(max(params["pages"] as? Int ?? 1, 1), 20)
    let place = try lockedPlace(app: app, params: params, session: session)
    try check()
    try place.requireUnchanged(app: app)
    try postScroll(at: place.onScreen, target: place.target, app: app, pages: direction == "down" ? pages : -pages, check: check)
    return posted(place.matched, in: place.window, of: app, session: session)
  case "drag":
    let start = try lockedPlace("from_", app: app, params: params, session: session)
    let end = try lockedPlace("to_", app: app, params: params, session: session)
    guard start.window.number == end.window.number else { throw HelperError(code: "invalid_request", message: "Both ends must be in the same window.") }
    try check()
    for place in [start, end] { try place.requireUnchanged(app: app) }
    try makeKey(start.window, app: app)
    try postDrag(from: start.onScreen, to: end.onScreen, target: start.target, app: app) {
      try check()
      for place in [start, end] { try place.requireUnchanged(app: app) }
    }
    let matched = [start.matched, end.matched].compactMap { $0 }
    return posted(matched.isEmpty ? nil : matched.joined(separator: " → "), in: start.window, of: app, session: session)
  case "press_key":
    let key = try KeyCombination.parse(try string(params, "key"))
    if let ran = try runShortcut(key, app: app, beforeRunning: check) { return ran }
    try requireNoMenuKey(key, app: app)
    try check()
    try postKey(key, app: app)
    return ["delivery": "key_events", "verified": false]
  case "type_text":
    let text = try nonEmptyString(params, "text")
    try requireTextForKeys(text)
    // The user may unlock the screen while a long text is typed.
    try postCheckedText(text, app: app, check: check)
    return ["delivery": "key_events", "verified": false]
  default:
    throw HelperError(code: "screen_locked", message: "\(method) does not work while the screen is locked.")
  }
}

private func posted(_ matched: String?, in window: LockedWindow, of app: AppIdentity, session: AgentSession) -> JSON {
  session.lock.withLock { session.actedWindows[app.pid] = window.number }
  var reply: JSON = ["delivery": "pointer_event", "verified": false]
  if let matched { reply["matched"] = matched } else { reply["window"] = window.title }
  return reply
}

// Chromium and Electron take input only in their key window, so a click makes its window key first, and later keys
// go to that window.
private func makeKey(_ window: LockedWindow, app: AppIdentity) throws {
  guard isChromiumApp(path: app.path) else { return }
  _ = try makeKeyInApp(window: window.inputNumber, app: app, try beginEffect())
}

func lockedWindow(app: AppIdentity, params: JSON) throws -> LockedWindow {
  var all = lockedWindows(pid: app.pid)
  var found = try windowIndex(params["window"], titles: all.map(\.title))
  let deadline = Date().addingTimeInterval(windowAppearsSeconds)
  while found == nil, Date() < deadline {
    try currentConnection()?.throwIfStopped()
    sleep(seconds: 0.05)
    all = lockedWindows(pid: app.pid)
    found = try windowIndex(params["window"], titles: all.map(\.title))
  }
  guard let index = found else {
    throw HelperError(code: "window_not_found", message: all.isEmpty
      ? "\(app.name) had no window on screen when the screen locked."
      : "There is no window \(params["window"] ?? ""); \(app.name) has \(all.count): \(all.enumerated().map { "\($0.offset):\"\(clamped($0.element.title))\"" }.joined(separator: " ")).")
  }
  return all[index]
}

// A window that is gone will not be drawn any more.
private func lockedWindowIsThere(_ number: CGWindowID) -> Bool {
  (CGWindowListCopyWindowInfo([.optionIncludingWindow], number) as? [Any])?.isEmpty == false
}

// One image pixel per window point, as unlocked screenshots, so the coordinates work with click_at.
func lockedImage(of window: LockedWindow) throws -> CGImage {
  try requirePermission(.screenRecording, for: "Seeing a window")
  guard let mainConnection, let captureWindowList else {
    throw HelperError(code: "action_failed", message: "This macOS cannot capture windows while the screen is locked.")
  }
  var number = window.number
  let deadline = Date().addingTimeInterval(windowAppearsSeconds)
  func capture() -> CGImage? { (captureWindowList(mainConnection(), &number, 1, captureOptions)?.takeRetainedValue() as? [CGImage])?.first }
  var picture = capture()
  while picture == nil, lockedWindowIsThere(window.number), Date() < deadline {
    try currentConnection()?.throwIfStopped()
    sleep(seconds: 0.05)
    picture = capture()
  }
  guard let captured = picture else { throw HelperError(code: "action_failed", message: "The window could not be captured.") }
  let width = wholePoints(window.bounds.width)
  let height = wholePoints(window.bounds.height)
  guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    throw HelperError(code: "action_failed", message: "The image could not be scaled.")
  }
  context.interpolationQuality = .high
  context.draw(captured, in: CGRect(x: 0, y: 0, width: width, height: height))
  guard let image = context.makeImage() else { throw HelperError(code: "action_failed", message: "The image could not be scaled.") }
  return image
}

func pictureReply(_ image: CGImage, title: String) throws -> JSON {
  guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
    throw HelperError(code: "action_failed", message: "The image could not be encoded.")
  }
  return ["png_base64": data.base64EncodedString(), "width": image.width, "height": image.height, "title": title,
          "note": "The screen is locked: this is the window as the window server last drew it."]
}
