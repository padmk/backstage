// The panels for opening and saving files, which a process of macOS draws in the app's window. Accessibility tells their
// elements as the app's own, but keys arrive only when they are sent to the process that draws them.

import AppKit
import ApplicationServices

private typealias ActualPid = @convention(c) (AXUIElement, UnsafeMutablePointer<pid_t>) -> AXError
private let actualPid = lookUp("_AXUIElementGetActualPid", as: ActualPid.self, in: dlopen(nil, RTLD_NOW))
let filePanelsAreReachable = actualPid != nil

private let panelFocusSeconds = 0.5
private let panelOpenSeconds = 0.3
private let panelTextSeconds = 1.0

// The process that draws the element. Without the private call it is the one Accessibility tells.
func drawingProcess(of element: AXUIElement) -> pid_t? {
  var pid = pid_t(0)
  if let actualPid, actualPid(element, &pid) == .success, pid > 0 { return pid }
  return AXUIElementGetPid(element, &pid) == .success ? pid : nil
}

// The process of the panel the element is in, if it is in one. Other parts drawn elsewhere, such as pages of WebKit, take
// their input through the app.
private func host(of element: AXUIElement, in app: AppIdentity) -> pid_t? {
  guard let pid = drawingProcess(of: element), pid != app.pid, executablePath(of: pid)?.contains("com.apple.appkit.xpc.openAndSavePanelService") == true else { return nil }
  return pid
}

private func receiver(for element: AXUIElement, in app: AppIdentity) throws -> AppIdentity {
  guard let pid = host(of: element, in: app) else { return app }
  try requireNoSecretOwner(element, in: app.pid)
  return AppIdentity(pid: pid, bundleId: app.bundleId, name: app.name, processStart: processStart(of: pid), path: app.path)
}

func keyReceiver(in app: AppIdentity) throws -> AppIdentity {
  try elementAttribute(AXUIElementCreateApplication(app.pid), kAXFocusedUIElementAttribute).map { try receiver(for: $0, in: app) } ?? app
}

// A click there raises the app's windows over the user's for some 30 ms, also with the panel as the key window (macOS 27.3.1).
// A question about the point ends at the app's sheet around the panel.
func requireNoPanel(at point: CGPoint, in app: AppIdentity) throws {
  var hit: AXUIElement?
  guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(app.pid), Float(point.x), Float(point.y), &hit) == .success, let hit,
        ([hit] + children(of: hit)).contains(where: { host(of: $0, in: app) != nil && frame(of: $0)?.contains(point) == true }) else { return }
  throw HelperError(code: "needs_foreground", message: "macOS draws this panel itself, and a click at a point in it would bring the app in front of the user. Press the control or the row by name, or use keys: cmd+shift+g takes the path of a folder.")
}

private func children(of element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

// A panel of an app in the background has the focus in none of its fields until its window is the key one inside the app.
// Returns whether there is one.
func giveKeysToPanel(of app: AppIdentity) throws -> Bool {
  let application = AXUIElementCreateApplication(app.pid)
  guard filePanelsAreReachable, let front = windows(of: application).first else { return false }
  let sheet = children(of: front).first { stringAttribute($0, kAXRoleAttribute) == kAXSheetRole }
  let panel = sheet ?? front
  let isHosted = { host(of: $0, in: app) != nil }
  guard children(of: panel).contains(where: isHosted), let number = windowNumber(of: panel) else { return false }
  if elementAttribute(application, kAXFocusedUIElementAttribute).map(isHosted) == true { return true }
  // The keys go out all the same: some panels take them hidden too.
  _ = ShownForRequest.showForKeyWindow(app)
  _ = try makeKeyInApp(window: number, app: app, try beginEffect())
  let deadline = Date().addingTimeInterval(panelFocusSeconds)
  while elementAttribute(application, kAXFocusedUIElementAttribute).map(isHosted) != true, Date() < deadline { sleep(seconds: 0.02) }
  // While a panel for saving is still opening, a new name makes it ignore Return.
  sleep(seconds: panelOpenSeconds)
  return true
}

// The other process takes keys at its own pace, and a Return that comes before the text shows does nothing.
func waitForPanel(of app: AppIdentity, toShow text: String) {
  guard let field = elementAttribute(AXUIElementCreateApplication(app.pid), kAXFocusedUIElementAttribute), host(of: field, in: app) != nil, !isSecureField(field) else { return }
  let deadline = Date().addingTimeInterval(panelTextSeconds)
  while textAttribute(field, kAXValueAttribute)?.contains(text) == false, Date() < deadline { sleep(seconds: 0.02) }
}
