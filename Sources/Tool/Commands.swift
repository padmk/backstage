// The command line: setting the app up and checking this Mac.

import Foundation
import HelperLink

private let grantWait: TimeInterval = 180
private let grantPoll: TimeInterval = 1
private let statusAttempts = 5

private let directories = Directories()

private func client() -> HelperClient {
  HelperClient(directories: directories, managesHelper: true, expectedBuild: appBuildOfOwnBundle())
}

private func printLine(_ text: String) {
  print(text)
  fflush(stdout)
}

// MARK: setup

// Read only the Backstage command at user scope. "claude mcp get" also connects to the server
// and can report a project entry instead. All writes still go through the client's own command.
enum MCPRegistration {
  case current, disabled, missing, replace

  // Claude Code still prefers an older file in its folder when that holds anything.
  static func claudeConfig(home: String, folder: String?) -> URL {
    let folder = folder.flatMap { $0.isEmpty ? nil : $0 }
    let older = URL(fileURLWithPath: folder ?? home + "/.claude").appendingPathComponent(".config.json")
    // try?: a file that is not there has no size.
    if let size = try? older.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 { return older }
    return URL(fileURLWithPath: folder ?? home).appendingPathComponent(".claude.json")
  }

  static func claude(in config: URL, name: String, executable: String) -> Self {
    // An absent or unreadable file never justifies removing an entry. Claude refuses duplicate adds.
    guard let root = try? JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? JSON,
          let servers = root["mcpServers"] as? JSON, let server = servers[name] as? JSON else { return .missing }
    return matches(server, executable: executable) ? .current : .replace
  }

  static func codex(_ result: ProcessOutput, executable: String) throws -> Self {
    // Codex can add over an old entry in one call. Leave a deliberate disablement alone.
    if result.status != 0, result.errors.contains("No MCP server named '\(Product.commandName)' found") { return .missing }
    guard result.status == 0, let server = try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? JSON,
          server["name"] as? String == Product.commandName else {
      throw HelperFailure(code: nil, message: "Could not read the Codex registration.")
    }
    if server["enabled"] as? Bool == false { return .disabled }
    guard let transport = server["transport"] as? JSON, matches(transport, executable: executable) else { return .missing }
    return .current
  }

  private static func matches(_ server: JSON, executable: String) -> Bool {
    (server["type"] == nil || server["type"] as? String == "stdio")
      && server["command"] as? String == executable && server["args"] as? [String] == ["mcp"]
  }
}

private enum MCPClient: String, CaseIterable {
  case claude, codex

  var name: String { self == .claude ? "Claude Code" : "Codex" }
  var scope: [String] { self == .claude ? ["-s", "user"] : [] }
  var remove: [String] { ["mcp", "remove", Product.commandName] + scope }
  var add: [String] { ["mcp", "add", Product.commandName] + scope + ["--", installedCommandPath, "mcp"] }

  func registration(using command: String) throws -> MCPRegistration {
    switch self {
    case .claude:
      let file = MCPRegistration.claudeConfig(home: NSHomeDirectory(), folder: ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"])
      return MCPRegistration.claude(in: file, name: Product.commandName, executable: installedCommandPath)
    case .codex:
      let result = try runProcess(command, ["mcp", "get", Product.commandName, "--json"], timeout: 60, allowFailure: true)
      return try MCPRegistration.codex(result, executable: installedCommandPath)
    }
  }
}

private func findCommand(_ name: String) -> String? {
  // Clients install into places a login shell adds to PATH, which an app or a script may not have.
  let extra = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/.npm-global/bin"]
  let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + extra
  return path.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
}

private func register() -> Bool {
  var ok = true
  for client in MCPClient.allCases {
    guard let command = findCommand(client.rawValue) else { continue }
    let label = "\"\(Product.commandName)\" MCP server"
    do {
      switch try client.registration(using: command) {
      case .current:
        printLine("The \(label) is already registered with \(client.name).")
        continue
      case .disabled:
        printLine("The \(label) stays disabled in \(client.name).")
        continue
      case .replace:
        try runProcess(command, client.remove, timeout: 60)
      case .missing: break
      }
      try runProcess(command, client.add, timeout: 60)
      printLine("Registered the \(label) with \(client.name). Restart its sessions to use it.")
    } catch {
      let shown = client.add.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
      printLine("Could not register the \(label) with \(client.name). Run: \(client.rawValue) \(shown)")
      ok = false
    }
  }
  return ok
}

private func openPane(_ pane: String) {
  // Opening System Settings only helps; the printed text says where to go.
  _ = try? runProcess("/usr/bin/open", [Product.privacyPaneURL(pane)], timeout: 15, allowFailure: true)
}

private func setupPermissions(_ helper: HelperClient) throws -> JSON {
  for attempt in 1... {
    do {
      return try helper.request("setup_permissions") as? JSON ?? [:]
    } catch {
      if attempt >= statusAttempts { throw error }
      Thread.sleep(forTimeInterval: grantPoll)
    }
  }
  return [:]
}

// The names are macOS 27.3's own.
private let overrideSteps = """
  In System Settings, under System & App Protection Override:
    1. Press + and choose \(Product.appName) under Recently Requested (or Choose App…: \(Product.installedAppPath)).
    2. Choose Override System Protections, not Choose Apps.
    3. Press OK at each item, then Allow System & App Protection Override.
  """

// macOS asks only once per service, so the Settings pane is the only prompt left after a refusal. A running
// process sees a new Accessibility grant, so the wait only polls.
private func waitForAccessibility(_ helper: HelperClient) -> Bool {
  let started = Date()
  var shownPane = false
  while Date().timeIntervalSince(started) < grantWait {
    // A helper that does not answer yet is asked again until the deadline.
    if let current = try? helper.request("setup_permissions") as? JSON, current["accessibility"] as? Bool == true { return true }
    if !shownPane {
      openPane("Privacy_Accessibility")
      shownPane = true
      if Product.accessibilityIsAnOverride {
        printLine(overrideSteps)
      } else {
        // macOS may leave the list empty, and then the app has to be added by hand.
        _ = try? runProcess("/usr/bin/open", ["-R", Product.installedAppPath], timeout: 15, allowFailure: true)
        printLine("If \(Product.appName) is not listed in the pane, drag it there from the Finder window: \(Product.installedAppPath)")
      }
    }
    Thread.sleep(forTimeInterval: grantPoll)
  }
  return false
}

private func resetGrant(_ service: String) {
  // The failure is printed; tccutil's reason adds nothing the user can act on.
  if (try? runProcess("/usr/bin/tccutil", ["reset", service, Product.bundleIdentifier], timeout: 30)) == nil {
    printLine("Could not reset \(service).")
  }
}

// Accessibility is the one permission setup needs. Screen Recording, for screenshots, and System Audio Recording, for
// record_audio, are optional and turned on later in the window, so setup shows no second prompt.
// Returns whether Accessibility is granted, and whether it already was, as on an update.
private func grantPermissions(signingChanged: Bool) throws -> (granted: Bool, already: Bool) {
  let helper = client()
  defer { helper.close() }
  let current = try setupPermissions(helper)
  // Entries for an earlier signature can still look enabled while they no longer apply.
  if signingChanged, current["screen_recording"] as? Bool != true { resetGrant("ScreenCapture") }
  if signingChanged, current["audio_recording"] as? String == "denied" { resetGrant("AudioCapture") }
  if current["accessibility"] as? Bool == true {
    if current["accessibility_for_chosen_apps"] as? Bool == true { printLine("Accessibility is granted for the apps you chose only. \(Product.appName) asks about any other once. Its window can allow every app, under Settings.") }
    return (true, true)
  }
  if signingChanged { resetGrant("Accessibility") }
  printLine("Grant Accessibility to \(Product.appName) in System Settings, which open now, so it can read windows, click and type.")
  do {
    _ = try helper.request("request_permissions")
  } catch {
    printLine("macOS did not show its prompt: \(describe(error))")
  }
  let granted = waitForAccessibility(helper)
  if !granted { printLine("Accessibility is still missing. Run this command again after granting it.") }
  return (granted, false)
}

private func setup(register shouldRegister: Bool) throws -> Int32 {
  if let problem = platformProblem() { throw HelperFailure(code: nil, message: problem) }
  guard let source = ownBundlePath() else {
    throw HelperFailure(code: nil, message: "Run setup from \(Product.appName).app: build it with make app, then run build/\(Product.appName).app/\(Product.commandRelativePath) setup.")
  }
  let installer = Installer(directories: directories)
  printLine("Installing \(Product.appName) into \((installer.installTarget() as NSString).deletingLastPathComponent)...")
  if try installer.install(from: source) {
    // Also a helper of the same build: once its bundle is replaced, macOS turns it away from every app it has not used
    // yet. Without managesHelper, since none is to be started for this.
    HelperClient(directories: directories, managesHelper: false, expectedBuild: nil).quitHelper()
  }
  let (granted, already) = try grantPermissions(signingChanged: installer.takeSigningChange())
  var status: Int32 = granted ? 0 : 1
  if shouldRegister, !register() { status = 1 }
  if granted, already {
    // An update: the user is working in another app, so nothing comes forward.
    printLine("\(Product.appName) is up to date. Its window, opened from \(Product.installedAppPath), shows what agents do and its settings.")
  } else if granted {
    // A running helper would show its window as it was left, so a fresh one is opened on Settings.
    HelperClient(directories: directories, managesHelper: false, expectedBuild: nil).quitHelper()
    // Opening the window only helps; setup has finished either way.
    _ = try? runProcess("/usr/bin/open", [Product.installedAppPath, "--args", Product.tabArgument, "settings"], timeout: 15, allowFailure: true)
    printLine("\(Product.appName) is ready: agents can use every app except password managers, sign-in and permission windows. Its window is open; under Settings you can exclude more apps and allow Screen Recording, for screenshots.")
  }
  printLine("For another MCP client, use this stdio server:")
  printLine(String(decoding: try JSONSerialization.data(withJSONObject: ["command": installedCommandPath, "args": ["mcp"]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), as: UTF8.self))
  return status
}

// MARK: doctor

private func doctor() -> Int32 {
  let installer = Installer(directories: directories)
  var checks: [(String, Bool, String)] = []
  let problem = platformProblem()
  let version = ProcessInfo.processInfo.operatingSystemVersion
  checks.append(("Apple silicon and macOS \(Product.minimumMacOS) or newer", problem == nil, problem ?? "macOS \(version.majorVersion).\(version.minorVersion)"))
  let installed = installer.isOurApp(Product.installedAppPath) && installer.isSignedHere(Product.installedAppPath)
  let current = ownBundlePath().map { $0 == Product.installedAppPath || installer.installedMatches($0) } ?? installed
  let appDetail = !installed ? "not installed or not signed on this Mac; run: \(commandHint()) setup"
    : !current ? "another build than this command; run: \(commandHint()) setup" : Product.installedAppPath
  checks.append(("App", installed && current, appDetail))
  var screenRecording: Bool?
  var audioRecording: String?
  var appAccess: [JSON] = []
  var privateCalls: [String: Bool] = [:]
  if installed && current {
    let helper = client()
    do {
      let reply = try helper.request("status") as? JSON ?? [:]
      let accessibility = reply["accessibility"] as? Bool == true
      let isLimited = reply["accessibility_for_chosen_apps"] as? Bool == true
      checks.append(("Accessibility", accessibility, !accessibility ? "missing; run: \(commandHint()) setup"
        : isLimited ? "granted for the apps you chose; others are asked about or refused" : "granted"))
      screenRecording = reply["screen_recording"] as? Bool
      audioRecording = reply["audio_recording"] as? String
      appAccess = reply["app_access"] as? [JSON] ?? []
      privateCalls = reply["private_calls"] as? [String: Bool] ?? [:]
    } catch {
      checks.append(("App running", false, describe(error)))
    }
    helper.close()
  }
  for (name, passed, detail) in checks { printLine("\(passed ? "ok  " : "FAIL") \(name): \(detail)") }
  if let screenRecording {
    printLine("\(screenRecording ? "ok  " : "--  ") Screen Recording: \(screenRecording ? "granted" : "optional, for screenshots; turn it on in the \(Product.appName) window, under Settings")")
  }
  // Optional: each only matters for the operations that use it, so a missing one is not a failure.
  let meaning = ["granted": "granted", "not_asked": "not asked yet", "denied": "off in System Settings", "unknown": "shown once the app runs"]
  if let audioRecording {
    let detail = audioRecording == "granted" ? "granted"
      : audioRecording == "unknown" ? "cannot be checked on this version of macOS, so record_audio is not available"
      : "optional, for record_audio; allow it in the \(Product.appName) window, under Settings (\(meaning[audioRecording] ?? audioRecording))"
    printLine("\(audioRecording == "granted" ? "ok  " : "--  ") System Audio Recording: \(detail)")
  }
  if !appAccess.isEmpty { printLine("App data for faster operations (allow it in the \(Product.appName) window):") }
  for entry in appAccess {
    let state = entry["state"] as? String ?? ""
    printLine("\(state == "granted" ? "ok  " : "--  ") \(entry["name"] as? String ?? ""): \(meaning[state] ?? state)")
  }
  // Background delivery and capture while locked use private macOS calls; a missing one degrades, it does not fail.
  let missing = privateCalls.filter { !$0.value }.keys.sorted()
  if !privateCalls.isEmpty {
    printLine("\(missing.isEmpty ? "ok  " : "--  ") Private macOS calls: \(missing.isEmpty ? "all found" : "missing \(missing.joined(separator: ", ")); the actions that use them fall back or report it")")
  }
  return checks.allSatisfy(\.1) ? 0 : 1
}

// MARK: uninstall

// Takes the app out: no login item, no MCP registrations, the app in the Trash. The settings and the
// signing identity stay, so a later setup keeps the permissions; --reset removes them too, after a confirmation.
private func uninstall(reset: Bool) throws -> Int32 {
  if reset {
    print("This also removes the settings, the activity log, agents' notes, the signing identity and the macOS permissions of \(Product.appName). Type yes to go on: ", terminator: "")
    fflush(stdout)
    guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
      printLine("Nothing was removed.")
      return 1
    }
  }
  // A test home never reaches the installed app, the Trash, the MCP clients or the macOS permissions.
  guard ProcessInfo.processInfo.environment["HELPER_TEST_HOME"] == nil else {
    printLine("A test home is set, so nothing was removed.")
    return 1
  }
  let helper = HelperClient(directories: directories, managesHelper: false, expectedBuild: nil)
  // A helper that is not running has nothing to prepare.
  _ = try? helper.request("prepare_uninstall")
  helper.close()
  Thread.sleep(forTimeInterval: 0.5)
  for client in MCPClient.allCases {
    guard let command = findCommand(client.rawValue) else { continue }
    // Only the clients whose entry was removed are reported; the others are left as they are.
    if (try? runProcess(command, client.remove, timeout: 60)) != nil {
      printLine("Removed the \"\(Product.commandName)\" MCP server from \(client.name).")
    }
  }
  for location in Product.appLocations where FileManager.default.fileExists(atPath: location) {
    let installer = Installer(directories: directories)
    guard installer.isOurApp(location) else {
      printLine("\(location) is another app, so it stays.")
      continue
    }
    try FileManager.default.trashItem(at: URL(fileURLWithPath: location), resultingItemURL: nil)
    printLine("Moved \(location) to the Trash.")
  }
  if reset {
    for directory in Set([directories.config, directories.data, directories.state]) where FileManager.default.fileExists(atPath: directory) {
      try FileManager.default.trashItem(at: URL(fileURLWithPath: directory), resultingItemURL: nil)
      printLine("Moved \(directory) to the Trash.")
    }
    // Nothing to delete is no failure of an uninstall.
    _ = try? runProcess("/usr/bin/defaults", ["delete", Product.bundleIdentifier], timeout: 15, allowFailure: true)
    // Nothing to reset is no failure of an uninstall.
    _ = try? runProcess("/usr/bin/tccutil", ["reset", "All", Product.bundleIdentifier], timeout: 30, allowFailure: true)
    printLine("Removed the macOS permissions of \(Product.appName) and what macOS keeps for it, such as window sizes.")
  } else {
    printLine("The settings and the signing identity stay, so a later setup keeps the permissions. To remove them too, run: \(Product.commandName) uninstall --reset")
  }
  return 0
}

// MARK: Dispatch

private func usage() -> Int32 {
  let name = Product.commandName
  FileHandle.standardError.write(Data("""
  Usage:
    \(name) setup [--no-register]     Install the app, ask for Accessibility, register with Claude Code and Codex
    \(name) doctor                    Check this Mac
    \(name) uninstall [--reset]       Remove the app, its login item and MCP registrations; --reset also its data
    \(name) mcp                       Serve MCP over stdio (MCP clients run this)
    \(name) tools [tool]              What agents can do, and how to call it from a shell
    \(name) call <tool> [name=value …] Run one tool; the arguments can also be one JSON object, or - to read it from stdin.
                                      --out <file> names the file for a screenshot, --session <name> shares element
                                      numbers with other callers
    \(name) version

  """.utf8))
  return 2
}

func describe(_ error: Error) -> String {
  if let failure = error as? HelperFailure { return failure.code.map { "\($0): \(failure.message)" } ?? failure.message }
  return "\(error)"
}

func runCommand(_ arguments: [String]) -> Int32 {
  do {
    switch arguments.first {
    case "setup":
      guard arguments == ["setup"] || arguments == ["setup", "--no-register"] else { return usage() }
      return try setup(register: arguments.count == 1)
    case "doctor": return doctor()
    case "uninstall":
      guard arguments == ["uninstall"] || arguments == ["uninstall", "--reset"] else { return usage() }
      return try uninstall(reset: arguments.count == 2)
    case "call": return callTool(Array(arguments.dropFirst()), directories: Directories(testHome: ProcessInfo.processInfo.environment["HELPER_TEST_HOME"]))
    case "tools":
      guard arguments.count <= 2, let guide = toolGuide(arguments.dropFirst().first) else { return usage() }
      printLine(guide)
      return 0
    case "version":
      printLine(Product.version)
      return 0
    default: return usage()
    }
  } catch {
    FileHandle.standardError.write(Data("\(Product.commandName): \(describe(error))\n".utf8))
    return 1
  }
}
