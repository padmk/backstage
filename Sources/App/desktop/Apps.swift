// Finding the app a request names, running or installed, and starting one in the background or handing it files.

import AppKit
import ApplicationServices

private let launchTimeoutSeconds = 20
// How long a starting app is watched for taking the focus, and how long it must leave it alone once started.
private let launchFocusWatchSeconds = 8.0
private let launchQuietSeconds = 1.5
// About one frame, so a window an app puts up as it starts hardly shows before the app is hidden again.
private let launchLookSeconds = 0.016
private let gateLookSeconds = 0.5
// A Chromium app takes the front as it starts, whatever it is asked, so it is looked at more often then.
private let launchWatchGapSeconds = 0.004
// How long an app started hidden for an operation may take to finish starting.
private let startSeconds = 20.0

// Runs AppKit work on the main thread, at once when already there, and waits for its result.
func onMain<T: Sendable>(_ work: @MainActor () throws -> T) rethrows -> T {
  if Thread.isMainThread { return try MainActor.assumeIsolated(work) }
  return try DispatchQueue.main.sync { try MainActor.assumeIsolated(work) }
}

func describe(_ app: NSRunningApplication) -> JSON {
  [
    "pid": Int(app.processIdentifier), "name": app.localizedName ?? "", "bundle_id": app.bundleIdentifier ?? "",
    "active": app.isActive, "hidden": app.isHidden,
  ]
}

func visibleApps() -> [NSRunningApplication] {
  onMain { NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular } }
}

// Those agents may use.
func openAppNames() -> [String] {
  let settings = Preferences.readAccessSettings()
  return visibleApps().compactMap { app in
    let bundleId = app.bundleIdentifier ?? ""
    guard AccessGate.access(bundleId: bundleId, pid: app.processIdentifier, settings: settings) == .allowed else { return nil }
    return app.localizedName ?? (bundleId.isEmpty ? "app" : bundleId)
  }
}

func identity(of app: NSRunningApplication, name fallback: String? = nil) -> AppIdentity {
  AppIdentity(
    pid: app.processIdentifier, bundleId: app.bundleIdentifier ?? "", name: app.localizedName ?? fallback ?? app.bundleIdentifier ?? "app",
    processStart: processStart(of: app), path: app.bundleURL?.path)
}

// What a request can name a running app by.
struct RunningCopy {
  let pid: pid_t
  var name: String?
  var bundleId: String?
  var path: String?
  // Kept, since macOS now and then has no answer for its pid asked again while the Mac is busy, and an app that runs
  // would be told of as one that does not.
  var app: NSRunningApplication?
}

extension RunningCopy {
  init(_ app: NSRunningApplication) {
    self.init(pid: app.processIdentifier, name: app.localizedName, bundleId: app.bundleIdentifier, path: app.bundleURL?.path, app: app)
  }
}

// Those a query names, by bundle id before name. Several are never told apart by which one started first.
func copies(of query: String, among apps: [RunningCopy]) -> [RunningCopy] {
  let lowered = query.lowercased()
  let ways: [(RunningCopy) -> Bool] = [
    { $0.bundleId?.lowercased() == lowered },
    { $0.name?.lowercased() == lowered },
    // Launching takes the name of its file too, which can differ: VoiceMemos.app is called Voice Memos.
    { $0.path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.lowercased() } == lowered },
    { String($0.pid) == query },
  ]
  return ways.lazy.map { apps.filter($0) }.first { !$0.isEmpty } ?? []
}

// Lazy tier matcher over live NSRunningApplication objects: identical precedence to `copies(of:among:)`,
// without reading bundleURL or properties of irrelevant processes.
@MainActor private func matchingRunningApps(of query: String, among apps: [NSRunningApplication]) -> [NSRunningApplication] {
  guard !apps.isEmpty else { return [] }
  let lowered = query.lowercased()
  let byBundle = apps.filter { $0.bundleIdentifier?.lowercased() == lowered }
  if !byBundle.isEmpty { return byBundle }
  let byName = apps.filter { $0.localizedName?.lowercased() == lowered }
  if !byName.isEmpty { return byName }
  let byFile = apps.filter { $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == lowered }
  if !byFile.isEmpty { return byFile }
  guard let pid = pid_t(query), String(pid) == query else { return [] }
  return apps.filter { $0.processIdentifier == pid }
}

// Apps with a Dock icon first. An app without one, such as Control Center, is reachable only when it has items
// in the menu bar, which are often its only interface; system processes such as the Dock stay out of reach.
func resolve(_ query: String) throws -> AppIdentity {
  enum InitialResolution: Sendable {
    case regularMatches([NSRunningApplication])
    case fallback(regular: [NSRunningApplication], accessoryMatches: [NSRunningApplication], other: [NSRunningApplication])
  }
  let initial: InitialResolution = onMain {
    var regular: [NSRunningApplication] = []
    var accessory: [NSRunningApplication] = []
    var other: [NSRunningApplication] = []
    for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
      switch app.activationPolicy {
      case .regular: regular.append(app)
      case .accessory: accessory.append(app)
      default: other.append(app)
      }
    }
    let found = matchingRunningApps(of: query, among: regular)
    if !found.isEmpty { return .regularMatches(found) }
    return .fallback(regular: regular, accessoryMatches: matchingRunningApps(of: query, among: accessory), other: other)
  }

  var matches: [NSRunningApplication] = []
  var isInBackground = false
  switch initial {
  case .regularMatches(let found):
    matches = found
  case .fallback(let regular, let accessoryMatches, let other):
    matches = accessoryMatches.filter { hasMenuExtras(pid: $0.processIdentifier) }
    if matches.isEmpty {
      isInBackground = !accessoryMatches.isEmpty || onMain { !matchingRunningApps(of: query, among: other).isEmpty }
    }
    // An app also goes by the other names it has in Finder. One that fits none is refused with those it may stand for.
    if matches.isEmpty, !isInBackground, Int(query) == nil, let id = Bundle(url: try installedApp(query))?.bundleIdentifier {
      matches = onMain { matchingRunningApps(of: id, among: regular) }
    }
  }

  guard matches.count < 2 else {
    let copies = onMain { matches.map(RunningCopy.init) }
    throw HelperError(code: "ambiguous", message: "\(copies.count) running apps are called \(query): \(copies.map { "pid \($0.pid) (\($0.path ?? $0.bundleId ?? "unknown"))" }.joined(separator: ", ")). Give the pid as app.")
  }
  guard let match = matches.first else {
    throw HelperError(code: "app_not_found", message: isInBackground ? "\(query) runs, but in the background only: it has no window and nothing in the menu bar. launch_app may have it open one."
      : "\(query) is not running. Use launch_app first.")
  }
  return identity(of: match)
}

private let firstWindowSeconds = 2.0

// The app an agent wants to look at, started as launch_app does when it does not run.
func resolveStarting(_ query: String, session: AgentSession, connection: Connection) throws -> (app: AppIdentity, isStarted: Bool) {
  do {
    return (try resolve(query), false)
  } catch let error as HelperError where error.code == "app_not_found" {
    let reply = try launch(query, session: session, connection: connection)
    // One that runs in the background only has nothing to look at.
    guard reply["already_running"] == nil, let pid = reply["pid"] as? Int else { throw error }
    let app = try resolve(String(pid))
    let application = AXUIElementCreateApplication(app.pid), deadline = Date().addingTimeInterval(firstWindowSeconds)
    while AXIsProcessTrusted(), windows(of: application).isEmpty, Date() < deadline {
      try connection.throwIfStopped()
      sleep(seconds: launchLookSeconds)
    }
    return (app, true)
  }
}

func notingStart(of app: AppIdentity, in reply: JSON) -> JSON {
  guard let tree = reply["tree"] as? String else { return reply.merging(["started": true]) { $1 } }
  return reply.merging(["tree": tree + "\n[\(app.name) was not running, so it was started in the background.]"]) { $1 }
}

private func hasMenuExtras(pid: pid_t) -> Bool {
  AXIsProcessTrusted() && attribute(AXUIElementCreateApplication(pid), "AXExtrasMenuBar") != nil
}

func installedIdentity(_ url: URL) throws -> AppIdentity {
  guard let bundleId = Bundle(url: url)?.bundleIdentifier else {
    throw HelperError(code: "app_not_found", message: "\(url.lastPathComponent) has no bundle identifier.")
  }
  return AppIdentity(pid: 0, bundleId: bundleId, name: url.deletingPathExtension().lastPathComponent, processStart: nil, path: url.path)
}

// With files, the app opens them, started if it is not running. Apps often come forward to show a file they were
// handed, so the app the user was in gets the focus back then too.
func launch(_ query: String, files paths: [String] = [], session: AgentSession, connection: Connection) throws -> JSON {
  let url = try installedApp(query)
  guard let bundle = Bundle(url: url), let bundleId = bundle.bundleIdentifier else {
    throw HelperError(code: "app_not_found", message: "\(query) has no bundle identifier.")
  }
  let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
  let target = AppIdentity(pid: 0, bundleId: bundleId, name: name, processStart: nil, path: url.path)
  try AccessGate.require(target, session: session)
  let files = try paths.map { try openableFile($0) }
  for file in files { try requireOpenable(file, in: target, session: session) }
  guard !files.isEmpty else {
    // Opening a running app sends it a reopen event, which can show a window and take the focus, so it is left as it is.
    func alreadyRunning() -> JSON? { runningApp(bundleId).map { describe($0).merging(["already_running": true]) { $1 } } }
    if runningApp(bundleId)?.isFinishedLaunching == false, isStartGateShown() { throw startsWithConsent(name) }
    if let reply = alreadyRunning() { return reply }
    // In turn with other requests too, so one that shows the app comes after the start, which keeps it hidden.
    return try AppLocks.with(bundleId, connection: connection) {
      try AccessGate.require(target, session: session)
      // Another request may have started it meanwhile.
      return try alreadyRunning() ?? openInApp(url, files: [], bundleId: bundleId, name: name)
    }
  }
  // Files reach the app in turn with other requests for it, so a document does not open under another agent's typing.
  return try AppLocks.with(bundleId, connection: connection) {
    try AccessGate.require(target, session: session)
    // Files arriving while the user works in the app would mix with what they do there.
    if let running = runningApp(bundleId) { try waitForUser(in: identity(of: running), connection: connection) }
    try connection.throwIfStopped()
    return try openInApp(url, files: files, bundleId: bundleId, name: name)
  }
}

// Opening a file must not start or change what the agent could not reach directly: an app is held to its own access, and
// Finder passes everything but a plain folder on to another app.
func requireOpenable(_ file: URL, in target: AppIdentity, session: AgentSession) throws {
  try requireNotOwnFile(file.path)
  let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
  let isPackage = values.isPackage == true
  if isPackage, let bundleId = Bundle(url: file)?.bundleIdentifier {
    try AccessGate.require(AppIdentity(pid: 0, bundleId: bundleId, name: file.deletingPathExtension().lastPathComponent, processStart: nil, path: file.path), session: session)
  }
  if target.bundleId.caseInsensitiveCompare("com.apple.finder") == .orderedSame, values.isDirectory != true || isPackage {
    throw HelperError(code: "invalid_arguments", message: "Finder only opens folders here. Pass \(file.lastPathComponent) to the app that should open it, start an app by its name, or show the file with Finder's operation reveal.")
  }
}

private func runningApp(_ bundleId: String) -> NSRunningApplication? {
  onMain { NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first { !$0.isTerminated } }
}

// NSWorkspace's answer to a launch, as the launched app or why it did not start.
private func launchHandler(_ outcome: AsyncOutcome<NSRunningApplication>, name: String) -> @Sendable (NSRunningApplication?, (any Error)?) -> Void {
  { app, error in
    if let app {
      outcome.set(.success(app))
    } else {
      outcome.set(.failure(error.map { HelperError(code: "action_failed", message: $0.localizedDescription) }
        ?? HelperError(code: "action_failed", message: "\(name) did not start.")))
    }
  }
}

private func launchResult(_ result: Result<NSRunningApplication, any Error>?, name: String) throws -> NSRunningApplication {
  guard let result else { throw HelperError(code: "timeout", message: "\(name) did not start in time.") }
  return try result.get()
}

// Whether an app Backstage starts stays hidden, where it works the same and covers nothing. Chromium draws no page
// while hidden and takes the front when it is shown again, so its apps start behind the user's windows.
// A Flutter app can take it for being put away and stays without a window, as LocalSend does.
func startsHidden(path: String) -> Bool { !isChromiumApp(path: path) && !isFlutterApp(path: path) }

// Chromium builds no page in a window that others cover whole, and shows no change of one it built. This switch of its own
// makes it go on as in a window that shows, so a page that works while nobody looks gets on. Reads do not rely on it: once the app
// was hidden it stops all the same (Chrome for Testing, macOS 27.3.1).
private let coveredDrawingSwitch = "--disable-backgrounding-occluded-windows"

// Starts the app, or hands a running one the files where it is, and keeps the focus where it was.
private func openInApp(_ url: URL, files: [URL], bundleId: String, name: String) throws -> JSON {
  let view = UsersView.now()
  return try view.keptClear(of: { runningApp(bundleId)?.processIdentifier }, every: launchWatchGapSeconds) { try openInApp(url, files: files, bundleId: bundleId, name: name, view: view) }
}

private func openInApp(_ url: URL, files: [URL], bundleId: String, name: String, view: UsersView) throws -> JSON {
  let existing = runningApp(bundleId)
  let isNew = existing == nil
  let staysHidden = existing.map { running in onMain { running.isHidden } } ?? startsHidden(path: url.path)
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = false
  configuration.hides = staysHidden
  configuration.addsToRecentItems = false
  if isNew, isChromiumApp(path: url.path) { configuration.arguments = [coveredDrawingSwitch] }
  let outcome = AsyncOutcome<NSRunningApplication>()
  let opened = launchHandler(outcome, name: name)
  try beginEffect()
  if files.isEmpty {
    NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: opened)
  } else {
    NSWorkspace.shared.open(files, withApplicationAt: url, configuration: configuration, completionHandler: opened)
  }
  let gateWasShown = isNew && isStartGateShown()
  var nextGateLook = Date().addingTimeInterval(gateLookSeconds)
  let launchDeadline = Date().addingTimeInterval(TimeInterval(launchTimeoutSeconds))
  var result = outcome.wait(until: .now() + launchLookSeconds)
  while result == nil {
    if staysHidden, let starting = runningApp(bundleId) { keepHidden(starting, view: view) }
    if Date() >= nextGateLook {
      nextGateLook = Date().addingTimeInterval(gateLookSeconds)
      if !gateWasShown, waitsToStart(bundleId), isStartGateShown() { throw startsWithConsent(name, files: !files.isEmpty) }
    }
    guard Date() < launchDeadline else {
      if gateWasShown, waitsToStart(bundleId), isStartGateShown() { throw startsWithConsent(name, files: !files.isEmpty) }
      // Files handed over may still open, and handing them over again would open them twice.
      throw files.isEmpty ? HelperError(code: "timeout", message: "\(name) did not start in time.")
        : HelperError(code: "outcome_unknown", message: "\(name) did not say in time whether it opened the files. Look at its windows before trying again.")
    }
    result = outcome.wait(until: .now() + launchLookSeconds)
  }
  let launched = try launchResult(result, name: name)
  waitWhileStarting(launched, staysHidden: staysHidden, isNew: isNew, view: view)
  if isNew, staysHidden {
    if interfaces(path: url.path).contains(.iPad), holdsBackContent(launched) { UsersView.showBehind(launched, stays: true) }
    // Not once the user has shown it themselves.
    else if onMain({ launched.isHidden }) { StartedHidden.add(launched.processIdentifier) }
  }
  let focusReturned = view.restore(from: launched.processIdentifier)
  // Some hand over to a copy that runs already, or to a helper with the same id, and end.
  let left = onMain { launched.isTerminated } ? runningApp(bundleId) : launched
  guard let left else {
    throw HelperError(code: files.isEmpty ? "action_failed" : "outcome_unknown", message: "\(name) started and quit again right away. list_apps tells whether another app runs in its place.")
  }
  var reply = describe(left)
  if focusReturned { reply["focus_returned"] = true }
  if !files.isEmpty { reply["opened"] = files.map(\.path) }
  return reply
}

// Its process can be there already while macOS asks.
private func waitsToStart(_ bundleId: String) -> Bool { runningApp(bundleId)?.isFinishedLaunching != true }

private func startsWithConsent(_ name: String, files: Bool = false) -> HelperError {
  HelperError(code: files ? "outcome_unknown" : "timeout", message: "\(name) has not started: macOS asks the user something first, as it does before an app from the internet opens for the first time. Only they answer it, so tell them."
    + (files ? " It opens the files once they agree, so do not hand them over again." : ""))
}

// Many apps activate or show themselves as they start, despite the request not to. Until that is over, `view` gives the
// app the user was in the focus back each time, and the new app is hidden again, or its windows go behind the user's.
private func waitWhileStarting(_ launched: NSRunningApplication, staysHidden: Bool, isNew: Bool, view: UsersView) {
  guard staysHidden || view.front.map({ $0.processIdentifier != launched.processIdentifier }) == true else { return }
  let deadline = Date().addingTimeInterval(launchFocusWatchSeconds)
  var quietSince = Date(), placed = Set<CGWindowID>()
  while Date() < deadline, !launched.isTerminated, !view.isLeftToUser {
    if isNew, !staysHidden { UsersView.placeBehindFront(launched.processIdentifier, except: &placed) }
    let isFront = onMain { NSWorkspace.shared.frontmostApplication?.processIdentifier } == launched.processIdentifier
    if isFront || (staysHidden && keepHidden(launched, view: view)) {
      quietSince = Date()
    } else if launched.isFinishedLaunching, Date().timeIntervalSince(quietSince) >= launchQuietSeconds {
      break
    }
    sleep(seconds: launchLookSeconds)
  }
}

// Hides the app when it shows itself, unless the user went to it. Returns whether it had to.
@discardableResult
private func keepHidden(_ app: NSRunningApplication, view: UsersView) -> Bool {
  guard !view.isLeftToUser, onMain({ !app.isHidden }) else { return false }
  _ = onMain { app.hide() }
  return true
}

// A hidden app never gets an event at a point, while its elements, menus and keys work.
func requireShown(_ app: AppIdentity) throws {
  guard onMain({ NSRunningApplication(processIdentifier: app.pid)?.isHidden }) == true else { return }
  throw HelperError(code: "point_covered", message: "\(app.name) is hidden, and clicks, drags and scrolling at a point do not reach a hidden app, so nothing was done. Show it behind the user's windows with set_window and state: shown, then try again.")
}

// Starts an app hidden and behind the user's work, without the windows it had open when it last quit, and waits
// until it has finished starting, because Apple events sent before then can go unanswered.
func startAppHidden(at path: String, name: String) throws -> NSRunningApplication {
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = false
  configuration.hides = true
  configuration.addsToRecentItems = false
  // Without it the app reopens the windows it had when it last quit, which can show alerts no one sees.
  configuration.arguments = ["-ApplePersistenceIgnoreState", "YES"]
  let outcome = AsyncOutcome<NSRunningApplication>()
  // Starting an app is an effect, also when a ready operation or a grant check starts it only to talk to it.
  try beginEffect()
  NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration, completionHandler: launchHandler(outcome, name: name))
  let deadline = Date().addingTimeInterval(startSeconds)
  guard let result = outcome.wait(until: .now() + startSeconds) else {
    throw HelperError(code: "timeout", message: "\(name) did not start in time.")
  }
  let launched = try launchResult(result, name: name)
  // Apple events sent before the app has finished starting can go unanswered.
  while !launched.isFinishedLaunching, Date() < deadline { sleep(seconds: 0.05) }
  return launched
}
