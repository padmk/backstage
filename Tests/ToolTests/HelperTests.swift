// The real app, built for tests, in a temporary home with its own settings. Nothing here needs macOS permissions;
// Finder is the running app.

import Darwin
import Foundation
import HelperLink
import Testing

private let finder = "com.apple.finder"

// The app's own binary outside a bundle: it takes --home and holds no permissions.
final class RealHelper {
  let process = Process()

  init(home: TemporaryHome, _ more: String...) throws {
    process.executableURL = URL(fileURLWithPath: appBinary)
    process.arguments = ["--background", "--home", home.path] + more
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = home.path
    process.environment = env
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    _ = try until { FileManager.default.fileExists(atPath: home.socketPath) ? true : nil }
  }

  deinit {
    process.terminate()
    process.waitUntilExit()
  }
}

// The command as a user runs it, against the test home, with `input` typed on its stdin.
func cli(_ home: TemporaryHome, input: String? = nil, _ arguments: String...) throws -> (output: String, status: Int32) {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: commandBinary)
  process.arguments = arguments
  var env = ProcessInfo.processInfo.environment
  env["HOME"] = home.path
  env["HELPER_TEST_HOME"] = home.path
  env["HELPER_NO_START"] = "1"
  process.environment = env
  let output = Pipe()
  process.standardOutput = output
  process.standardError = output
  let typed = Pipe()
  process.standardInput = input == nil ? FileHandle.nullDevice : typed
  try process.run()
  if let input {
    typed.fileHandleForWriting.write(Data(input.utf8))
    // The child may have ended already; the test checks what it printed.
    try? typed.fileHandleForWriting.close()
  }
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return (String(decoding: data, as: UTF8.self), process.terminationStatus)
}

// A process that talks to the app's socket directly.
// Unchecked: what the helper sent and whether it closed are read and written holding `lock`; the descriptor is a
// constant.
final class RawSocket: @unchecked Sendable {
  // Closed by the reader once the reads end, never by this object, so its number is not reused while still in use.
  private let descriptor: OwnedDescriptor
  private let lock = NSLock()
  private var text = ""
  private var closedByHelper = false

  init(_ path: String) throws {
    let opened = socket(AF_UNIX, SOCK_STREAM, 0)
    var noSignal: Int32 = 1
    setsockopt(opened, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (index, byte) in path.utf8.enumerated() { raw[index] = byte }
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(opened, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else {
      close(opened)
      throw TestFailure("Could not connect to \(path)")
    }
    let owned = OwnedDescriptor(opened)
    descriptor = owned
    Thread { [weak self] in
      // The descriptor stays open while this reads, so the read never reaches another number.
      defer { owned.close() }
      var buffer = [UInt8](repeating: 0, count: 65536)
      while true {
        let count = read(owned.value, &buffer, buffer.count)
        guard let self else { return }
        guard count > 0 else {
          self.lock.withLock { self.closedByHelper = true }
          return
        }
        let chunk = String(decoding: buffer[0..<count], as: UTF8.self)
        self.lock.withLock { self.text += chunk }
      }
    }.start()
  }

  // Ends the reads, so the reader closes the descriptor.
  deinit { descriptor.ifOpen { shutdown($0, SHUT_RDWR) } }

  var received: String { lock.withLock { text } }

  var ended: Bool { lock.withLock { closedByHelper } }

  // The replies so far, by their id.
  var replies: [Object] { received.split(separator: "\n").compactMap { parseLine(String($0)) } }

  func send(_ text: String) {
    let data = Array((text + "\n").utf8)
    descriptor.ifOpen { descriptor in
      var offset = 0
      while offset < data.count {
        let written = data[offset...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        if written <= 0 { return }
        offset += written
      }
    }
  }
}

private struct Setup {
  let home = TemporaryHome()
  let helper: RealHelper
  let server: ServerProcess

  // The app as a new user has it, or with the given settings and files from an earlier version, there before it starts.
  init(settings: String? = nil, approvals: String? = nil) throws {
    try settings?.write(toFile: home.path + "/settings.json", atomically: true, encoding: .utf8)
    try approvals?.write(toFile: home.path + "/approvals.json", atomically: true, encoding: .utf8)
    helper = try RealHelper(home: home)
    server = try ServerProcess(home: home)
    _ = try server.initialize("claude-code")
  }
}

private let finderExcluded = #"{"everyAppConfirmed":true,"excludedApps":["com.apple.finder"]}"#

// A request that got past the gate reads the window, or fails later for want of Accessibility, which this build
// holds only when the process that runs the tests has it.
private func passedGate(_ result: Object) -> Bool {
  result["isError"] as? Bool != true || ["permission_missing", "window_not_found", "screen_locked"].contains { textOf(result).hasPrefix($0 + ":") }
}

// A refusal for another reason is told apart from a request let into the app, which is a hole.
private func expectNotAllowed(_ result: Object, _ start: String = "not_allowed", _ given: String = "", sourceLocation: SourceLocation = #_sourceLocation) {
  #expect(!passedGate(result), "LET INTO THE EXCLUDED APP \(given): \(textOf(result))", sourceLocation: sourceLocation)
  #expect(textOf(result).hasPrefix(start), "\(given): \(textOf(result))", sourceLocation: sourceLocation)
}

private func apps(_ server: ServerProcess) throws -> [Object] {
  (parseLine(textOf(try server.call("list_apps")))?["apps"] as? [Object]) ?? []
}

@Suite struct HelperTests {
  @Test func aNewUserHasEveryAppAtOnce() throws {
    let setup = try Setup()
    let listed = try #require(try apps(setup.server).first { $0["bundle_id"] as? String == finder })
    #expect(listed["access"] == nil)
    let result = try setup.server.call("get_window_state", ["app": finder])
    #expect(passedGate(result), "\(textOf(result))")
    // The app's own settings file, written since, does not turn the new user into one with an earlier list.
    let settings = try String(contentsOfFile: setup.home.path + "/settings.json", encoding: .utf8)
    #expect(parseLine(settings.replacingOccurrences(of: "\n", with: ""))?["everyAppConfirmed"] as? Bool == true)
  }

  @Test func anExcludedAppIsRefusedByEachWayToNameIt() throws {
    let setup = try Setup(settings: finderExcluded)
    let listed = try #require(try apps(setup.server).first { $0["bundle_id"] as? String == finder })
    #expect(listed["access"] as? String == "excluded")
    for app in [finder, "Finder", "fInDeR", String(listed["pid"] as? Int ?? 0)] {
      expectNotAllowed(try setup.server.call("get_window_state", ["app": app]), "not_allowed: The user excluded Finder", app)
    }
  }

  @Test(arguments: [
    ("screenshot", #"{}"#), ("press", #"{"element":1}"#), ("set_value", #"{"element":1,"value":"x"}"#),
    ("type_text", #"{"text":"x"}"#), ("press_key", #"{"key":"return"}"#), ("scroll", #"{"element":1,"direction":"down"}"#),
    ("click_at", #"{"x":1,"y":1}"#), ("drag", #"{"from_x":1,"from_y":1,"to_x":2,"to_y":2}"#), ("launch_app", "{}"),
  ])
  func eachActionStaysOutOfAnExcludedApp(tool: String, arguments: String) throws {
    let setup = try Setup(settings: finderExcluded)
    var given = parseLine(arguments)!
    given["app"] = finder
    expectNotAllowed(try setup.server.call(tool, given))
  }

  @Test(arguments: [
    #"{"tool":"type_text","name":"Subject","text":""}"#, #"{"tool":"press","name":" "}"#, #"{"tool":"read_text","near":"Total","role":""}"#,
    #"{"tool":"get_window_state","screenshot":true}"#,
  ])
  func aPlanWithAStepThatCannotWorkRunsNone(step: String) throws {
    let setup = try Setup(settings: finderExcluded)
    let steps = [["tool": "press", "name": "OK"], parseLine(step)!] as [Object]
    // The excluded app would refuse the first step.
    let answer = textOf(try setup.server.call("run_actions", ["app": finder, "steps": steps]))
    #expect(answer.contains("Step 2") || answer.contains("step 2"), "\(answer)")
    #expect(!answer.contains("not_allowed"), "\(answer)")
  }

  // After an update from a version with a list, that list decides until the user agrees to the change.
  @Test func anEarlierListDecidesUntilConfirmed() throws {
    let setup = try Setup(approvals: #"{"approvals":[{"bundle_id":"com.example.listed","signer":"team:A"}]}"#)
    #expect(try apps(setup.server).first { $0["bundle_id"] as? String == finder }?["access"] as? String == "unconfirmed")
    #expect(textOf(try setup.server.call("get_window_state", ["app": finder])).hasPrefix("not_confirmed"))
    let listed = try Setup(approvals: #"{"approvals":[{"bundle_id":"com.apple.finder","signer":"platform"}]}"#)
    let result = try listed.server.call("get_window_state", ["app": finder])
    #expect(passedGate(result), "\(textOf(result))")
  }

  @Test func theExclusionHoldsForAProcessThatTalksToTheSocketDirectly() throws {
    let setup = try Setup(settings: finderExcluded)
    let socket = try RawSocket(setup.home.socketPath)
    socket.send(line(["id": 1, "method": "press", "params": ["app": finder, "element": 1, "pid": 1]]))
    let reply = try until { socket.received.contains("\n") ? parseLine(socket.received.components(separatedBy: "\n")[0]) : nil }
    #expect(reply["result"] == nil, "LET INTO THE EXCLUDED APP: \(reply)")
    #expect((reply["error"] as? Object)?["code"] as? String == "not_allowed", "\(reply)")
  }

  @Test func refusesTheLoginWindow() throws {
    let setup = try Setup()
    #expect(try setup.server.call("get_window_state", ["app": "com.apple.loginwindow"])["isError"] as? Bool == true)
  }

  @Test(arguments: ["../../tmp/evil", "/Applications/Calculator", "x/y"])
  func launchAppRefusesAPath(query: String) throws {
    let setup = try Setup()
    #expect(textOf(try setup.server.call("launch_app", ["app": query])).hasPrefix("invalid_request"))
  }

  @Test func launchAppReportsAnAppThatIsNotInstalled() throws {
    let setup = try Setup()
    #expect(textOf(try setup.server.call("launch_app", ["app": "No Such App 123"])).hasPrefix("app_not_found"))
  }

  @Test func survivesAClientThatDisconnectsDuringAReply() throws {
    let setup = try Setup()
    for _ in 0..<20 {
      // The listen queue is short, so a connection may have to try again.
      let socket = try until { try? RawSocket(setup.home.socketPath) }
      socket.send(line(["id": 1, "method": "list_apps"]))
    }
    Thread.sleep(forTimeInterval: 0.2)
    #expect(setup.helper.process.isRunning)
    let other = try ServerProcess(home: setup.home)
    #expect(try !apps(other).isEmpty)
  }

  @Test func answersBadJSONOnTheSocketAndKeepsServing() throws {
    let setup = try Setup()
    let socket = try RawSocket(setup.home.socketPath)
    socket.send("{broken")
    _ = try until { socket.received.contains("invalid_request") ? true : nil }
    socket.send(line(["id": 2, "method": "nonsense"]))
    _ = try until { socket.received.contains("unknown_method") ? true : nil }
  }

  // The refusal names no request; the connection closes when the line is still incomplete past the limit.
  @Test func refusesARequestOverTheSizeLimitAndKeepsServing() throws {
    let setup = try Setup()
    let socket = try RawSocket(setup.home.socketPath)
    socket.send(line(["id": 1, "method": "list_apps", "params": ["padding": String(repeating: "x", count: maxFrameBytes + 1)]]))
    let refusal = try until { socket.replies.first }
    #expect((refusal["error"] as? Object)?["code"] as? String == "request_too_large")
    #expect(refusal["id"] is NSNull)
    let other = try RawSocket(setup.home.socketPath)
    other.send(line(["id": 2, "method": "list_apps"]))
    _ = try until { other.replies.first { ($0["id"] as? Int) == 2 } }
  }

  @Test func refusesRequestsBeyondTheQueueOfOneConnection() throws {
    let setup = try Setup()
    let socket = try RawSocket(setup.home.socketPath)
    let count = 200
    socket.send((1...count).map { line(["id": $0, "method": "list_apps"]) }.joined(separator: "\n"))
    let replies = try until { socket.replies.count == count ? socket.replies : nil }
    let busy = replies.filter { ($0["error"] as? Object)?["code"] as? String == "busy" }
    #expect(!busy.isEmpty)
    #expect(replies.count - busy.count >= 64)
    #expect(replies.allSatisfy { $0["result"] != nil || ($0["error"] as? Object)?["code"] as? String == "busy" })
  }

  @Test func setupAsksOnlyForTheGrantsItUses() throws {
    let setup = try Setup()
    let socket = try RawSocket(setup.home.socketPath)
    socket.send(line(["id": 1, "method": "setup_permissions"]))
    let answer = try until { socket.replies.first }
    let report = try #require(answer["result"] as? Object)
    #expect(Set(report.keys) == ["accessibility", "accessibility_for_chosen_apps", "screen_recording", "audio_recording"])
  }

  @Test func refusesConnectionsBeyondTheLimitAndServesOnceOneCloses() throws {
    let setup = try Setup()
    // The listen queue is short, so a connection may have to try again; one that answers holds its place.
    var open = try (0..<64).map { _ in try until { try? RawSocket(setup.home.socketPath) } }
    for socket in open { socket.send(line(["id": 1, "method": "hello"])) }
    _ = try until { open.allSatisfy { !$0.replies.isEmpty } ? true : nil }
    let refused = try RawSocket(setup.home.socketPath)
    _ = try until { refused.ended ? true : nil }
    #expect(open.allSatisfy { !$0.ended })
    open.removeLast()
    let later = try until { () -> RawSocket? in
      // A connection the full listen queue refuses is tried again.
      guard let socket = try? RawSocket(setup.home.socketPath) else { return nil }
      socket.send(line(["id": 2, "method": "list_apps"]))
      // A connection that gets no answer yet is tried again.
      return (try? until(timeout: 1) { socket.replies.isEmpty ? nil : true }) != nil ? socket : nil
    }
    #expect(later.replies.first?["result"] != nil)
    withExtendedLifetime(open) {}
  }

  @Test func cancelsAQueuedRequestAndRunsALaterOneWithTheSameId() throws {
    let setup = try Setup()
    let socket = try RawSocket(setup.home.socketPath)
    let queued = (1...30).map { line(["id": $0, "method": "list_apps"]) }
    socket.send((queued + [line(["method": "cancel", "params": ["id": 30]])]).joined(separator: "\n"))
    let cancelled = try until { socket.replies.first { ($0["id"] as? Int) == 30 } }
    #expect((cancelled["error"] as? Object)?["code"] as? String == "cancelled")
    #expect(socket.replies.filter { ($0["id"] as? Int) ?? 0 < 30 }.allSatisfy { $0["result"] != nil })
    socket.send(line(["id": 30, "method": "list_apps"]))
    let again = try until { socket.replies.filter { ($0["id"] as? Int) == 30 }.dropFirst().first }
    #expect(again["result"] != nil)
  }

  @Test func skipsARequestWhoseDeadlineHasPassed() throws {
    let setup = try Setup()
    let socket = try RawSocket(setup.home.socketPath)
    socket.send(line(["id": 1, "method": "list_apps", "deadline": 1]))
    _ = try until { socket.received.contains("expired") ? true : nil }
  }

  @Test func keepsItsFilesPrivateToTheUser() throws {
    let setup = try Setup()
    _ = try setup.server.call("get_window_state", ["app": finder])
    for name in ["helper.sock", "decisions.jsonl", "settings.json"] {
      let mode = (try FileManager.default.attributesOfItem(atPath: setup.home.path + "/" + name)[.posixPermissions] as? Int) ?? 0o777
      #expect(mode & 0o077 == 0, "\(name)")
    }
  }

  @Test func logsTheFirstUseOfAnAppWithoutContent() throws {
    let setup = try Setup()
    for _ in 0..<2 { _ = try setup.server.call("wait_for", ["app": finder, "text": "secret text", "timeout": 0.5]) }
    let log = try String(contentsOfFile: setup.home.path + "/decisions.jsonl", encoding: .utf8)
    let entries = log.split(separator: "\n").compactMap { parseLine(String($0)) }
    #expect(entries.map { $0["decision"] as? String } == ["used"])
    #expect(entries.last?["app"] as? String == finder)
    #expect(entries.last?["client"] as? String == "claude-code")
    #expect(!log.contains("secret"))
  }

  @Test func setupRejectsUnexpectedArgumentsBeforeInstallation() throws {
    let home = TemporaryHome()
    for flag in ["--help", "-h", "--no-regster", "extra"] {
      let result = try cli(home, "setup", flag)
      #expect(result.status == 2)
      #expect(result.output.contains("Usage:"))
    }
    #expect(try cli(home, "setup", "--no-register", "--help").status == 2)
    #expect(try cli(home, "setup", "--no-register", "--no-register").status == 2)
  }

  @Test func uninstallRejectsUnexpectedArgumentsBeforeRemoval() throws {
    let home = TemporaryHome()
    for flag in ["--help", "-h", "--resett", "extra"] {
      let result = try cli(home, "uninstall", flag)
      #expect(result.status == 2)
      #expect(result.output.contains("Usage:"))
    }
    #expect(try cli(home, "uninstall", "--reset", "--help").status == 2)
    #expect(try cli(home, "uninstall", "--reset", "--reset").status == 2)
  }

  // Only the refusal: the confirmed path also moves the installed app to the Trash and resets the real macOS
  // permissions and MCP registrations, which no test may touch.
  @Test func uninstallWithResetChangesNothingWithoutYes() throws {
    let home = TemporaryHome()
    let kept = home.path + "/.config/backstage"
    try FileManager.default.createDirectory(atPath: kept, withIntermediateDirectories: true)
    for answer in ["no\n", "\n", ""] {
      let result = try cli(home, input: answer, "uninstall", "--reset")
      #expect(result.status == 1)
      #expect(result.output.contains("Nothing was removed."))
      #expect(FileManager.default.fileExists(atPath: kept))
    }
  }

  @Test func theAppCardListsOperationsWithoutTheAppRunning() throws {
    let setup = try Setup()
    let card = textOf(try setup.server.call("describe_app", ["app": "Reminders"]))
    #expect(card.hasPrefix("Reminders (com.apple.reminders)"))
    #expect(card.contains("Operations, for run_operation"))
    #expect(textOf(try setup.server.call("describe_app", ["app": "com.apple.Passwords"])).hasPrefix("not_allowed"))
  }

  @Test func aNoteComesBackInTheAppCard() throws {
    let setup = try Setup()
    #expect(parseLine(textOf(try setup.server.call("note", ["app": "Reminders", "text": "Sync takes a while."])))?["saved"] as? Bool == true)
    #expect(textOf(try setup.server.call("describe_app", ["app": "Reminders"])).contains("Sync takes a while."))
  }

  @Test func explainsItsCommands() throws {
    let result = try cli(TemporaryHome(), "nonsense")
    #expect(result.status == 2)
    #expect(result.output.contains("backstage doctor"))
  }

  @Test func readingAnAppThatIsNotInstalledSaysSo() throws {
    let setup = try Setup()
    // The open apps come with it, so the agent can tell which one half a name stands for.
    for tool in ["get_window_state", "press", "launch_app"] {
      let arguments: Object = tool == "press" ? ["app": "No Such App 123", "name": "OK"] : ["app": "No Such App 123"]
      let refusal = textOf(try setup.server.call(tool, arguments))
      #expect(refusal.hasPrefix("app_not_found: No Such App 123 is not installed") && refusal.contains("Open now: "))
    }
  }

  @Test func theDockIsNotReachableAsAnApp() throws {
    let setup = try Setup()
    #expect(textOf(try setup.server.call("get_window_state", ["app": "Dock"])).hasPrefix("app_not_found"))
  }
}
