// The request router. Every request that touches an app resolves it, passes the gate, and proves the process is
// still the one resolved, because a pid can be reused.

import AppKit
import ApplicationServices

func handle(method: String, params: JSON, connection: Connection) throws -> Any {
  let session = connection.session
  switch method {
  case "hello":
    session.lock.withLock {
      session.clientName = sessionClientName(params["client_name"])
    }
    if params["shared_session"] as? Bool == true { session.table.startNew(SharedSessionNumbers.next) }
    // A session handed over from an older command numbers its elements apart from the numbers it held before.
    if let first = params["first_element_number"] as? Int ?? (params["element_number_limit"] != nil ? 1 : nil) {
      session.table.startNumbering(at: first, limit: params["element_number_limit"] as? Int)
    }
    return ["version": Configuration.version, "build": Configuration.build] as JSON

  case "setup_permissions", "status":
    // An update must not wait on another app's Automation grant. Only doctor needs the full list.
    var reply: JSON = [
      "accessibility": AXIsProcessTrusted(), "accessibility_for_chosen_apps": accessibilityIsForChosenApps,
      "screen_recording": CGPreflightScreenCaptureAccess(), "audio_recording": permissionState(.audioRecording).rawValue,
    ]
    if method == "status" {
      reply["version"] = Configuration.version
      reply["build"] = Configuration.build
      reply["screen_locked"] = isScreenLocked()
      reply["private_calls"] = privateCallAvailability()
      reply["app_access"] = installedAppGrants().map { ["name": $0.name, "state": grantState($0).rawValue] as JSON }
    }
    return reply

  case "request_permissions":
    let accessibility = isTrustedAskingForAccessibility()
    // Screen Recording is optional and asked for only when the user chooses Allow in the window, never over the socket.
    return ["accessibility": accessibility, "screen_recording": CGPreflightScreenCaptureAccess()] as JSON

  case "quit":
    RequestActivity.quitWhenEnded()
    return [:] as JSON

  // Before the app goes to the Trash: it no longer starts at login or shows in the menu bar, and it quits.
  case "prepare_uninstall":
    // Uninstalling goes on: a login item left behind points at a removed app, which macOS skips.
    if Preferences.isInstalledCopy, LaunchAtLogin.state != .off { try? LaunchAtLogin.set(false) }
    Preferences.showsMenuBarItem = false
    RequestActivity.quitWhenEnded()
    return [:] as JSON

  case "list_apps":
    // With app: that one app, running or only installed, without starting it.
    let locked = isScreenLocked()
    var reply: JSON = ["screen_locked": locked]
    if locked { reply["windows_while_locked"] = Preferences.worksInWindowsWhileLocked }
    let isFree = screenIsFree(isLocked: locked)
    if isFree { reply["screen_free"] = true }
    session.lock.withLock { session.wasToldScreenIsFree = isFree }
    let reach = AccessibilityReach.now()
    if reach != .everyApp { reply["accessibility"] = reach.rawValue }
    if let query = params["app"] as? String {
      let app = try requestedApp(query)
      reply["app"] = ["name": app.name, "bundle_id": app.bundleId, "running": app.pid != 0, "access": reach.mark(AccessGate.access(app), covers: accessibilityCovers(app.bundleId)) ?? AppAccess.allowed.rawValue]
      return reply
    }
    let accessSettings = Preferences.readAccessSettings()
    reply["apps"] = visibleApps().map { running in
      var entry = describe(running)
      // Most apps are allowed, so only the others say so.
      let access = AccessGate.access(bundleId: running.bundleIdentifier ?? "", pid: running.processIdentifier, settings: accessSettings)
      if let mark = reach.mark(access, covers: accessibilityCovers(running.bundleIdentifier ?? "")) { entry["access"] = mark }
      return entry
    }
    let dialogs = recordSystemDialogs(systemDialogs(), in: session)
    if !dialogs.isEmpty { reply["system_dialogs"] = dialogs }
    return reply

  case "list_windows":
    return try listWindows(params: params, session: session)

  // It takes the app's lock for each look rather than for the whole wait.
  case "wait_for":
    let app = try resolve(string(params, "app"))
    try AccessGate.require(app, session: session)
    try connection.throwIfStopped()
    try requireAccessibility(for: app)
    return try PeekingWindow.waiting(for: app, connection: connection) { try waitFor(app: app, params: params, connection: connection) }

  case "launch_app":
    guard params["files"] == nil || params["files"] is [String] else {
      throw HelperError(code: "invalid_arguments", message: "files must be a list of paths.")
    }
    return try launch(string(params, "app"), files: params["files"] as? [String] ?? [], session: session, connection: connection)

  case "describe_app":
    return try describeApp(params, session: session, connection: connection)

  case "note":
    return try addNote(params, session: session)

  // Each step takes the lock of its own app.
  case "run_actions":
    return try runActions(params: params, session: session, connection: connection)

  case "run_operation":
    return try runOperation(params, session: session, connection: connection)

  // The one thing agents may do in macOS's own dialogs, whose process is out of reach otherwise.
  case "press" where isNoticeHost(params["app"]):
    // In turn, so two agents do not answer one notice twice.
    return try AppLocks.with("com.apple.UserNotificationCenter", connection: connection) { try ignoreCrashNotice(params: params) }

  default:
    break
  }

  guard let appMethod = AppMethod(rawValue: method) else {
    throw HelperError(code: "unknown_method", message: "Unknown method \(method).")
  }

  if appMethod == .getWindowState || appMethod == .screenshot {
    let (app, isStarted) = try resolveStarting(string(params, "app"), session: session, connection: connection)
    let reply = try handleAppRequest(appMethod, app: app, params: params, session: session, connection: connection)
    return isStarted ? (reply as? JSON).map { notingStart(of: app, in: $0) } ?? reply : reply
  }
  return try handleAppRequest(appMethod, app: resolve(string(params, "app")), params: params, session: session, connection: connection)
}

// Runs a read step inside a same-app plan group against the group's already-resolved process, keeping every gate and
// process-identity check without re-resolving or silently retargeting another copy.
func handlePinnedRead(method: String, app: AppIdentity, params: JSON, session: AgentSession, connection: Connection) throws -> Any {
  if method == "wait_for" {
    try AccessGate.require(app, session: session)
    try requireSameProcess(app)
    try connection.throwIfStopped()
    try requireAccessibility(for: app)
    return try PeekingWindow.waiting(for: app, connection: connection) { try waitFor(app: app, params: params, connection: connection) }
  }
  guard let appMethod = AppMethod(rawValue: method) else {
    throw HelperError(code: "unknown_method", message: "Unknown method \(method).")
  }
  return try handleAppRequest(appMethod, app: app, params: params, session: session, connection: connection)
}

private func handleAppRequest(_ appMethod: AppMethod, app: AppIdentity, params: JSON, session: AgentSession, connection: Connection) throws -> Any {
  let method = appMethod.rawValue
  try AccessGate.require(app, session: session)
  try requireSameProcess(app)
  try requireScreenUnlocked(method, params: params, app: app, session: session)
  if appMethod.waitsForUser { try waitForUser(in: app, connection: connection) }
  return try AppLocks.with(app.bundleId, connection: connection) {
    // Checked again after the wait: the user may have excluded the app, or it may have quit, meanwhile.
    try AccessGate.require(app, session: session)
    try requireSameProcess(app)
    serve(app, in: session)
    try requireScreenUnlocked(method, params: params, app: app, session: session)
    if appMethod.waitsForUser { try requireUserNotWorking(in: app) }
    try connection.throwIfStopped()
    if worksInLockedWindows(), worksOnLockedWindows(method, params: params) {
      if method != "screenshot" { try requireAccessibility(for: app) }
      return try lockedWindowRequest(method, app: app, params: params, session: session)
    }
    return try performAppRequest(appMethod, app: app, params: params, session: session, connection: connection)
  }
}

// An app a request names, running or only installed. A bundle id that is never available is answered as such
// even when this Mac does not have it.
func requestedApp(_ query: String) throws -> AppIdentity {
  do {
    return try resolve(query)
  } catch let error as HelperError where error.code == "app_not_found" {
    // The installed app answers for one that is not running.
  }
  do {
    return try installedIdentity(try installedApp(query))
  } catch where isNeverAvailable(query) {
    return AppIdentity(pid: 0, bundleId: query, name: query, processStart: nil, path: nil)
  }
}

// The requests on one app's windows. Each case says whether it waits while the user works in the app, and the
// switch in performAppRequest runs it, so a new request cannot miss either.
enum AppMethod: String, CaseIterable {
  case getWindowState = "get_window_state", screenshot, readText = "read_text", recordAudio = "record_audio"
  case setWindow = "set_window", close
  case press, setValue = "set_value", typeText = "type_text", selectText = "select_text", pressKey = "press_key", scroll, drag
  case clickAt = "click_at"

  // A request that changes the app, or records it, waits while the user works in it; reads do not.
  var waitsForUser: Bool {
    switch self {
    case .getWindowState, .screenshot, .readText: false
    case .recordAudio, .setWindow, .close: true
    case .press, .setValue, .typeText, .selectText, .pressKey, .scroll, .drag, .clickAt: true
    }
  }
}

private func performAppRequest(_ appMethod: AppMethod, app: AppIdentity, params: JSON, session: AgentSession, connection: Connection) throws -> Any {
  switch appMethod {
  case .recordAudio:
    return try recordAudio(app: app, params: params, session: session, connection: connection)

  case .getWindowState:
    try MenuBarItems.requireNotInterrupted(in: app, session: session)
    return try windowState(app: app, params: params, session: session)

  case .screenshot:
    let application = try applicationElement(app)
    try MenuBarItems.requireNotInterrupted(in: app, session: session)
    MenuBarItems.noteUse(of: app.pid)
    // What the agent has just opened from the menu bar is in front of the app's windows, and only a panel is one of them.
    let opened = params["window"] == nil ? MenuBarItems.shownPart(of: app.pid) : nil
    return try captureWindow(app: app, window: opened ?? selectWindow(application, params: params), recognizeText: params["text"] as? Bool == true)

  case .readText:
    try requireAccessibility(for: app)
    return try readText(app: app, params: prepareAction("read_text", app: app, params: params, session: session).params, session: session)

  case .setWindow:
    try requireScreenStillFree(params, session: session)
    guard params["foreground"] as? Bool != true else { return try setWindow(app: app, params: params) }
    return try UsersView.keeping(from: app) { try setWindow(app: app, params: params) }

  case .close:
    return try UsersView.keeping(from: app) { try closeWindowOrApp(app: app, params: params) }

  case .press, .setValue, .typeText, .selectText, .pressKey, .scroll, .drag, .clickAt:
    try requireAccessibility(for: app)
    return try session.table.holdingNumbers(of: app.pid) {
      let prepared = try prepareAction(appMethod.rawValue, app: app, params: params, session: session)
      let before = baseline(app: app, params: prepared.params, session: session, given: prepared.baseline)
      let shown = ShownForRequest(app)
      defer { shown.end() }
      return try acting(app: app, session: session, before: before) { link in
        try performAction(prepared, app: app, session: session, link: &link) { shown.beginForAction(prepared.tool, app: app) }
      }
    }
  }
}
