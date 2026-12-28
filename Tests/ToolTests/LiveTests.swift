// The real command and the installed app operating a real app in the background, with LIVE=1. They need the app
// installed with Accessibility (`make install`). Results come from the fixture's own log, never from the reply.
// The steps of a test share one fixture and run in order. BENCH=1 measures latency instead (see bench/README.md).

import AppKit
import Darwin
import Foundation
import Synchronization
import Testing

let fixtureBundleId = "app.foreverbeta.backstage.fixture"
let fixtureName = "Test Fixture"
private let fixtureSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("Fixtures/target/main.swift").path

private let buildFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent(".build").path
private let register = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

// The fixture app, built into a bundle of its own and opened in the background, logging to a file. With `isOpened: false`
// it is only installed for macOS, under a bundle id of its own, so that Backstage starts this copy.
final class Fixture {
  // Compile once per test run. Each test still signs and launches a fresh bundle and owns its log.
  private static let executable = Result {
    let folder = TemporaryHome()
    return try withExtendedLifetime(folder) {
      let file = URL(fileURLWithPath: folder.path).appendingPathComponent("fixture")
      try run("/usr/bin/swiftc", [fixtureSource, "-o", file.path])
      return try Data(contentsOf: file)
    }
  }

  let directory: TemporaryHome
  var bundle: String { directory.path + "/\(fixtureName).app" }
  var logPath: String { directory.path + "/fixture.jsonl" }

  let bundleId: String

  init(isOpened: Bool = true, _ options: String...) throws {
    bundleId = isOpened ? fixtureBundleId : fixtureBundleId + ".started"
    // macOS finds no apps in the temporary folders.
    directory = isOpened ? TemporaryHome() : TemporaryHome(in: buildFolder)
    let macOS = bundle + "/Contents/MacOS"
    try FileManager.default.createDirectory(atPath: macOS, withIntermediateDirectories: true)
    let file = URL(fileURLWithPath: macOS + "/fixture")
    try Self.executable.get().write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    try """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>\(bundleId)</string>
    <key>CFBundleName</key><string>\(fixtureName)</string>
    <key>CFBundleExecutable</key><string>fixture</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    </dict></plist>
    """.write(toFile: bundle + "/Contents/Info.plist", atomically: true, encoding: .utf8)
    try sign(bundle)
    guard isOpened else {
      try run(register, ["-f", bundle])
      return
    }
    try run("/usr/bin/open", ["-g", "-j", "-n", bundle, "--args"] + options + [logPath])
    _ = try until(timeout: 15) { events("ready").count == 1 ? true : nil }
  }

  func events() -> [Object] {
    // No log yet means no events yet.
    guard let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { parseLine(String($0)) }
  }

  func events(_ name: String) -> [Object] { events().filter { $0["event"] as? String == name } }

  deinit {
    // A fixture that is not running has nothing to stop.
    _ = try? run("/usr/bin/pkill", ["-f", bundle + "/Contents/MacOS/fixture"])
    // One that macOS does not know needs no forgetting.
    if bundleId != fixtureBundleId { _ = try? run(register, ["-u", bundle]) }
  }
}

// With this Mac's Backstage signing identity when there is one, so macOS knows the fixture by that
// certificate across builds; ad hoc otherwise.
private func sign(_ bundle: String) throws {
  let data = NSHomeDirectory() + "/.local/share/backstage"
  // No identity file means no Backstage certificate on this Mac; the fixture stays signed ad hoc.
  if let hash = try? String(contentsOfFile: data + "/signing.identity", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
     FileManager.default.fileExists(atPath: data + "/signing.keychain-db") {
    try run("/usr/bin/security", ["unlock-keychain", "-p", "", data + "/signing.keychain-db"])
    try run("/usr/bin/codesign", ["--force", "--sign", hash, "--keychain", data + "/signing.keychain-db", bundle])
  } else {
    try run("/usr/bin/codesign", ["--force", "--sign", "-", bundle])
  }
}

@discardableResult
func run(_ path: String, _ arguments: [String]) throws -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: path)
  process.arguments = arguments
  let output = Pipe()
  process.standardOutput = output
  process.standardError = FileHandle.nullDevice
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw TestFailure("\(path) \(arguments.joined(separator: " ")) failed") }
  return String(decoding: data, as: UTF8.self)
}

// The command against the user's real files and the installed app, as an MCP client runs it.
// Unchecked: the replies and the next id are read and written holding `lock`, waits for a reply go through
// `arrived`, and the process and its input are constants.
final class LiveServer: @unchecked Sendable {
  let process = Process()
  private let input = Pipe()
  private let lock = NSLock()
  private var messages: [Int: Object] = [:]
  private var nextId = 1
  // Signalled for each reply, so a wait ends as soon as its answer arrives rather than at the next poll.
  private let arrived = NSCondition()

  // With `home`, the development build that serves there instead of the installed app.
  init(command: String = ProcessInfo.processInfo.environment["LIVE_COMMAND"] ?? commandBinary, home: TemporaryHome? = nil) throws {
    if let home { process.environment = ProcessInfo.processInfo.environment.merging(["HELPER_TEST_HOME": home.path]) { $1 } }
    process.executableURL = URL(fileURLWithPath: command)
    process.arguments = ["mcp"]
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let descriptor = output.fileHandleForReading.fileDescriptor
    Thread { [weak self] in
      var pending = Data()
      var buffer = [UInt8](repeating: 0, count: 65536)
      while true {
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        guard count > 0, let self else { return }
        pending.append(contentsOf: buffer[0..<count])
        while let end = pending.firstIndex(of: 0x0A) {
          if let message = parseLine(String(decoding: pending[pending.startIndex..<end], as: UTF8.self)), let id = message["id"] as? Int {
            self.arrived.lock()
            self.lock.withLock { self.messages[id] = message }
            self.arrived.broadcast()
            self.arrived.unlock()
          }
          pending = Data(pending[pending.index(after: end)...])
        }
      }
    }.start()
    _ = try request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as Object, "clientInfo": ["name": "backstage-live-test", "version": "1"]])
  }

  deinit { process.terminate() }

  func request(_ method: String, _ params: Object, timeout: TimeInterval = 200) throws -> Object {
    let id = lock.withLock { () -> Int in
      defer { nextId += 1 }
      return nextId
    }
    input.fileHandleForWriting.write(Data((line(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) + "\n").utf8))
    let deadline = Date().addingTimeInterval(timeout)
    arrived.lock()
    defer { arrived.unlock() }
    while true {
      if let message = lock.withLock({ messages[id] }) { return message }
      guard arrived.wait(until: deadline) else { throw TestFailure("No answer to \(method) in time") }
    }
  }

  // A plan's reply without the window texts that follow it.
  func plan(_ steps: [Object]) throws -> Object {
    let content = try call("run_actions", ["steps": steps])["content"] as? [Object] ?? []
    return parseLine(content.first?["text"] as? String ?? "") ?? [:]
  }

  func call(_ name: String, _ arguments: Object = [:], app: String? = fixtureBundleId) throws -> Object {
    var given = arguments
    if let app { given["app"] = app }
    return try request("tools/call", ["name": name, "arguments": given])["result"] as? Object ?? [:]
  }

  // Full trees, since these checks look for elements; reading only the changes is checked by hand.
  func read(_ arguments: Object = [:]) throws -> String {
    var given = arguments
    given["full"] = true
    return textOf(try call("get_window_state", given))
  }
}

func number(of pattern: String, in tree: String) throws -> Int {
  guard let found = tree.split(separator: "\n").first(where: { $0.range(of: pattern, options: .regularExpression) != nil }),
        let number = Int(found.trimmingCharacters(in: .whitespaces).split(separator: " ")[0]) else {
    throw TestFailure("No element matches \(pattern) in:\n\(tree)")
  }
  return number
}

// The bundle id of the app in front; nil for one without any.
func frontApp() throws -> String? {
  let front = try run("/usr/bin/lsappinfo", ["front"]).trimmingCharacters(in: .whitespacesAndNewlines)
  let answer = try run("/usr/bin/lsappinfo", ["info", "-only", "bundleid", front])
  // Without this the checks that an app stayed in the background would pass on an answer nobody can read.
  try #require(answer.contains("bundleID="), "\(answer)")
  return answer.firstMatch(of: /bundleID="([^"]*)"/).map { String($0.1) }
}

// Every ordinary window on the screen, front to back, with its position.
private func windowsInOrder() -> [String] {
  (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [Object] ?? [])
    .filter { $0[kCGWindowLayer as String] as? Int == 0 }
    .map { "\($0[kCGWindowOwnerName as String] ?? "") \($0[kCGWindowNumber as String] ?? 0) \(($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null)" }
}

// What shows on the screen, on a grid of points: the number of the window on top, or 0 where it is one of the fixture's.
private func picture() -> [Int] {
  let all = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [Object] ?? [])
    .filter { $0[kCGWindowLayer as String] as? Int == 0 && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0 }
    .map { window in
      (number: window[kCGWindowOwnerName as String] as? String == fixtureName ? 0 : window[kCGWindowNumber as String] as? Int ?? -1,
       bounds: (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null)
    }
  // The fixture's windows and its sheet, which lies in the main one.
  return stride(from: 180, to: 980, by: 20).flatMap { x in
    stride(from: 100, to: 1000, by: 20).map { y in all.first { $0.bounds.contains(CGPoint(x: x, y: y)) }?.number ?? -1 }
  }
}

// Where the fixture shows now and another app's window did before.
private func covered(since before: [Int]) -> Int { zip(before, picture()).count { $0 > 0 && $1 == 0 } }

// Whether a window of the fixture came on the screen at any moment until `stop`.
private final class ScreenWatch: Sendable {
  private let state = Mutex((isOver: false, seen: Set<String>()))
  init() {
    Thread.detachNewThread { [self] in
      while !state.withLock({ $0.isOver }) {
        let shown = windowsInOrder().filter { $0.hasPrefix(fixtureName) }
        state.withLock { $0.seen.formUnion(shown) }
        usleep(3_000)
      }
    }
  }

  func stop() -> Set<String> { state.withLock { $0.isOver = true; return $0.seen } }
}

private let live = ProcessInfo.processInfo.environment["LIVE"] == "1"

// Kept apart from the others, since for some seconds it shows a menu and a popover in front of whoever is at the Mac.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LIVE_FOREGROUND"] == "1", "LIVE_FOREGROUND=1 opens a menu and a popover of the fixture in the menu bar"))
struct LiveForegroundTests {
  @Test(.timeLimit(.minutes(2)))
  func opensAndClosesItemsInTheMenuBar() throws {
    let fixture = try Fixture("--menu-bar"), server = try LiveServer()
    func reply(_ tool: String, _ arguments: Object) throws -> Object { parseLine(textOf(try server.call(tool, arguments))) ?? [:] }
    let items = try server.read(["menu_extras": true])
    let menu = try number(of: #"MenuBarItem.*"Fixture Menu""#, in: items), popover = try number(of: #"MenuBarItem.*"Fixture Popover""#, in: items)
    let front = try frontApp()

    // Without foreground nothing is sent, by any route.
    #expect(textOf(try server.call("press", ["element": popover])).hasPrefix("menu_requires_user"))
    #expect(textOf(try server.call("click_at", ["element": popover])).hasPrefix("menu_requires_user"))
    #expect(fixture.events("popover_opened").isEmpty)
    // With it only an item in the menu bar is meant, never what a window has or only draws.
    for name in ["Press Me", "Canvas"] {
      #expect(textOf(try server.call("press", ["name": name, "foreground": true, "timeout": 0])).hasPrefix("not_found"))
    }
    #expect(fixture.events("press").isEmpty && fixture.events("raw_click").isEmpty)

    let opened = try reply("press", ["name": "Fixture Popover", "foreground": true])
    #expect(opened["verified"] as? Bool == true, "\(opened)")
    #expect(try server.read(["menu_extras": true]).contains("Button \"In Popover\""))
    #expect(textOf(try server.call("press", ["element": popover, "foreground": true])).contains("unchanged"))
    #expect((try server.call("screenshot")["content"] as? [Object])?.first?["type"] as? String == "image")
    _ = try server.call("press", ["name": "In Popover"])
    #expect(fixture.events("popover_press").count == 1)
    // A menu inside it would take its place in the watch, and the popover would stay open for good.
    #expect(textOf(try server.call("press", ["name": "More In Popover", "foreground": true])).contains("is still open"))
    #expect(try reply("press", ["element": popover])["verified"] as? Bool == true)
    #expect(fixture.events("popover_opened").count == 1 && fixture.events("popover_closed").count == 1)
    #expect(try frontApp() == front)

    // A menu closes without running anything, and by running one of its commands.
    #expect(try reply("press", ["element": menu, "foreground": true])["verified"] as? Bool == true)
    #expect((try server.call("screenshot")["content"] as? [Object])?.first?["type"] as? String == "image")
    #expect(try reply("press", ["element": menu])["verified"] as? Bool == true)
    #expect(fixture.events("status_command").isEmpty)
    #expect(try reply("press", ["element": menu, "foreground": true])["verified"] as? Bool == true)
    _ = try server.call("press", ["name": "Fixture Command"])
    _ = try until { fixture.events("status_command").count == 1 ? true : nil }
    #expect(!(try server.read(["menu_extras": true])).contains("\"Fixture Menu\" selected"))
    #expect(try frontApp() == front)
  }

  // A menu button does not tell what it opens, so one that opens a sheet takes the same way.
  @Test(.timeLimit(.minutes(2)))
  func opensMenuButtonsOfAWindow() throws {
    let fixture = try Fixture("--menu-bar"), server = try LiveServer(), window = "Fixture Other"
    func reply(_ tool: String, _ arguments: Object) throws -> Object {
      let text = textOf(try server.call(tool, arguments))
      return try #require(parseLine(text), "\(text)")
    }
    let front = try frontApp()
    for name in ["Fixture Actions", "Add Fixture"] {
      #expect(textOf(try server.call("press", ["name": name, "window": window])).hasPrefix("menu_requires_user"))
    }
    #expect(fixture.events("add_fixture").isEmpty)

    let menu = try reply("press", ["name": "Fixture Actions", "window": window, "foreground": true])
    #expect(menu["verified"] as? Bool == true, "\(menu)")
    #expect(try reply("press", ["name": "Fixture Actions", "window": window])["verified"] as? Bool == true)
    #expect(fixture.events("button_command").isEmpty)
    _ = try server.call("press", ["name": "Fixture Actions", "window": window, "foreground": true])
    let pressed = textOf(try server.call("press", ["name": "Fixture Action", "window": window]))
    _ = try until { fixture.events("button_command").count == 1 ? true : nil }
    #expect(!pressed.hasPrefix("menu_requires_user"), "\(pressed)")

    // No window of a hidden app becomes the key one.
    _ = try reply("set_window", ["state": "shown"])
    let sheet = try reply("press", ["name": "Add Fixture", "window": window, "foreground": true])
    #expect(fixture.events("add_fixture").count == 1, "\(sheet)")
    #expect("\(sheet["state"] ?? "")".contains("Sheet"), "\(fixture.events("add_fixture")) \(sheet)")
    #expect(try frontApp() == front)
  }
}

@Suite(.serialized, .enabled(if: live, "LIVE=1 runs the live test against the installed app"))
struct LiveTests {
  @Test(.timeLimit(.minutes(1)))
  func aPressReportsOnlyWhatTheReadCouldSee() throws {
    let fixture = try Fixture()
    let server = try LiveServer()
    let button = try number(of: "Press Me", in: server.read())
    // The full window contains the counter. A read cut at the first line needs a fresh baseline.
    let limited = try server.read(["max_elements": 1])
    try #require(limited.contains("[Partial:"))
    func press() throws -> Object {
      let reply = textOf(try server.call("press", ["element": button]))
      let state = try #require(parseLine(reply)?["state"] as? Object)
      #expect(state["unknown"] == nil)
      return state
    }
    #expect(try press()["changed"] as? Bool == true)
    // The button on its own does not show the counter, even though the press worked.
    let part = try server.read(["root": button])
    try #require(part.contains("Press Me") && !part.contains("presses:"))
    #expect(try press()["changed"] as? Bool == false)
    #expect(fixture.events("press").count == 2)
    #expect(fixture.events("press").allSatisfy { $0["active"] as? Bool == false })
  }

  @Test(.timeLimit(.minutes(1)))
  func aMenuCommandGoesToTheWindowAskedFor() throws {
    let fixture = try Fixture()
    let server = try LiveServer(), before = picture()
    for window in ["Fixture Other", "Fixture Main", "Fixture Other", "Fixture Main", "Fixture Other"] {
      let count = fixture.events("kept").count
      let reply = textOf(try server.call("press", ["menu": "Fixture Document > Keep Document", "window": window]))
      #expect(reply.contains("\"path\""), "\(reply)")
      _ = try until(timeout: 3) { fixture.events("kept").count == count + 1 ? true : nil }
      #expect(fixture.events("kept").last?["detail"] as? String == window, "\(reply)")
    }
    #expect(textOf(try server.call("press", ["menu": "Keep Document", "window": "No Such Window"])).hasPrefix("window_not_found"))
    #expect(fixture.events("kept").count == 5)
    // The title is looked for as it is with that window, so the other window's command never runs in its place.
    for (window, title, other) in [("Fixture Main", "Mute Main", "Mute Other"), ("Fixture Other", "Mute Other", "Mute Main")] {
      let count = fixture.events("muted").count
      let refused = textOf(try server.call("press", ["menu": other, "window": window]))
      #expect(refused.hasPrefix("not_found"), "\(refused)")
      let reply = textOf(try server.call("press", ["menu": title, "window": window]))
      #expect(reply.contains("\"path\""), "\(reply)")
      _ = try until(timeout: 3) { fixture.events("muted").count == count + 1 ? true : nil }
      #expect(fixture.events("muted").last?["detail"] as? String == title)
    }
    #expect(covered(since: before) == 0)
    #expect(try frontApp() != fixtureBundleId)
  }

  @Test(.timeLimit(.minutes(5)))
  func operatesTheFixtureInTheBackground() throws {
    let fixture = try Fixture()
    let server = try LiveServer()
    let state = parseLine(textOf(try server.call("list_apps", app: nil))) ?? [:]
    try #require(state["screen_locked"] as? Bool != true, "The screen is locked: unlock it to run the live test.")
    var findings: [String] = []
    defer { print("Delivery findings:\n" + findings.joined(separator: "\n")) }

    // Reads a window, and numbers stay the same across reads.
    let first = try server.read()
    #expect(first.contains("app=\"\(fixtureName)\""))
    #expect(first.contains("Press Me"))
    #expect(try number(of: "Press Me", in: first) == number(of: "Press Me", in: try server.read()))

    // press works in the background and reports the change.
    let pressed = parseLine(textOf(try server.call("press", ["element": try number(of: "Press Me", in: first)]))) ?? [:]
    _ = try until { fixture.events("press").count == 1 ? true : nil }
    #expect(pressed["delivery"] as? String == "accessibility")
    #expect((pressed["state"] as? Object)?["changed"] as? Bool == true)
    #expect(fixture.events("press")[0]["active"] as? Bool == false)
    #expect(try frontApp() != fixtureBundleId)

    // set_value reaches a text field and a slider, and refuses what is not a number for the slider.
    _ = try server.call("set_value", ["element": try number(of: #"placeholder="Plain""#, in: try server.read()), "value": "hello"])
    #expect(try server.read().contains(#"value="hello""#))
    let slider = try number(of: #"^\s*\d+ Slider"#, in: try server.read())
    _ = try server.call("set_value", ["element": slider, "value": "75"])
    #expect(textOf(try server.call("set_value", ["element": slider, "value": "75"])).contains(#""delivery":"unchanged""#))
    #expect(try server.read().range(of: #"Slider[^\n]*value="75"#, options: .regularExpression) != nil)
    #expect(try server.call("set_value", ["element": slider, "value": "abc"])["isError"] as? Bool == true)
    #expect(try server.read().range(of: #"Slider[^\n]*value="75"#, options: .regularExpression) != nil)

    // A secure field's value is never shown.
    _ = try server.call("set_value", ["element": try number(of: #"placeholder="Secret""#, in: try server.read()), "value": "hunter2"])
    let afterSecret = try server.read()
    #expect(afterSecret.contains(#"placeholder="Secret""#) || afterSecret.contains("secure"))
    #expect(!afterSecret.contains("hunter2"))

    // type_text with an element reaches that element, not the focused one.
    let otherTextBefore = fixture.events("other_text").count
    _ = try server.call("type_text", ["element": try number(of: #"placeholder="Plain""#, in: try server.read()), "text": "typed"])
    Thread.sleep(forTimeInterval: 0.2)
    #expect(try server.read().range(of: #"value="[^"]*typed"#, options: .regularExpression) != nil)
    #expect(fixture.events("other_text").count == otherTextBefore)

    // type_text reaches an empty field in the background, in a second window.
    let other = try server.read(["window": 1])
    #expect(other.contains(#"placeholder="Other""#))
    let typed = parseLine(textOf(try server.call("type_text", ["element": try number(of: #"placeholder="Other""#, in: other), "text": "first"]))) ?? [:]
    #expect(typed["verified"] as? Bool == true)
    #expect(try server.read(["window": 1]).contains(#"value="first""#))
    _ = try server.read(["window": 0])

    // Line breaks: refused in a one-line field, and without an element.
    #expect(try server.call("type_text", ["element": try number(of: #"placeholder="Plain""#, in: try server.read(["window": 0])), "text": "a\nb"])["isError"] as? Bool == true)
    let unplaced = try server.call("type_text", ["text": "a\nb"])
    #expect(unplaced["isError"] as? Bool == true)
    #expect(textOf(unplaced).contains("press_key"))

    // A sheet is flagged and can be closed.
    _ = try server.call("press", ["element": try number(of: "Open Sheet", in: try server.read(["window": 0]))])
    _ = try until { fixture.events("sheet_opened").count == 1 ? true : nil }
    let open = try server.read(["window": 0])
    #expect(open.split(separator: "\n")[0].contains("+sheet"))
    _ = try server.call("press", ["element": try number(of: "Close Sheet", in: open)])
    _ = try until { fixture.events("sheet_closed").count == 1 ? true : nil }
    Thread.sleep(forTimeInterval: 0.5)
    #expect(try frontApp() != fixtureBundleId)

    // A blocking modal reports an unknown outcome instead of a failure to retry.
    let modal = try server.call("press", ["element": try number(of: "Open Modal", in: try server.read(["window": 0]))])
    _ = try until { fixture.events("modal_opened").count == 1 ? true : nil }
    findings.append("Blocking modal press replied: \(textOf(modal).prefix(120))")
    #expect(!textOf(modal).contains("action_failed"))
    let listed = parseLine(textOf(try server.call("list_apps", app: nil)))?["apps"] as? [Object] ?? []
    #expect(listed.contains { $0["bundle_id"] as? String == fixtureBundleId })
    // A read that fails is reported through the findings below.
    let afterModal = (try? server.read(["window": 0])) ?? ""
    if let close = afterModal.split(separator: "\n").first(where: { $0.contains("Close Modal") }) {
      _ = try server.call("press", ["element": Int(close.trimmingCharacters(in: .whitespaces).split(separator: " ")[0])!])
    } else {
      _ = try server.call("press_key", ["key": "return"])
    }
    // The timeout is the finding.
    if (try? until(timeout: 8) { fixture.events("modal_closed").count == 1 ? true : nil }) == nil { findings.append("Could not close the modal in the background.") }
    Thread.sleep(forTimeInterval: 0.5)
    #expect(try frontApp() != fixtureBundleId)

    // A screenshot's size matches window coordinates.
    let shot = try server.call("screenshot", ["window": 0])
    if shot["isError"] as? Bool == true {
      findings.append("Screenshot: \(textOf(shot))")
      #expect(textOf(shot).contains("Screen Recording"))
    } else {
      let content = shot["content"] as? [Object] ?? []
      let details = parseLine(content.last?["text"] as? String ?? "") ?? [:]
      #expect(content.first?["type"] as? String == "image")
      #expect((details["width"] as? Int ?? 0) >= 300 && (details["height"] as? Int ?? 0) >= 300)
    }

    // click_at reaches a view without accessibility, press_key follows it there, and the front app stays in front.
    _ = try server.call("press_key", ["key": "a"])
    Thread.sleep(forTimeInterval: 0.3)
    #expect(fixture.events("raw_key").isEmpty)
    let point = (fixture.events("ready")[0]["detail"] as? String ?? "0,0").split(separator: ",").compactMap { Double($0) }
    _ = try server.call("click_at", ["x": point[0], "y": point[1], "window": 0])
    _ = try until { fixture.events("raw_click").count == 1 ? true : nil }
    _ = try server.call("press_key", ["key": "b"])
    _ = try until { fixture.events("raw_key").count == 1 ? true : nil }
    #expect(fixture.events("raw_key")[0]["active"] as? Bool == false)
    findings.append("Fixture active at: \(fixture.events().filter { $0["active"] as? Bool == true }.map { $0["event"] as? String ?? "" }.joined(separator: " "))")
    if let area = try server.read(["window": 0]).split(separator: "\n").first(where: { $0.contains("ScrollArea") }) {
      let scrolled = try server.call("scroll", ["element": Int(area.trimmingCharacters(in: .whitespaces).split(separator: " ")[0])!, "direction": "down"])
      findings.append("scroll: \(textOf(scrolled).prefix(80))")
    }
    #expect(try frontApp() != fixtureBundleId)

    // The point outside a window is refused.
    let outside = try server.call("click_at", ["x": 100000, "y": 1])
    #expect(outside["isError"] as? Bool == true)
    #expect(textOf(outside).contains("out_of_window"))
  }

  @Test(.timeLimit(.minutes(2)))
  func actsByNameAndInPlans() throws {
    let fixture = try Fixture()
    let server = try LiveServer()
    try #require(parseLine(textOf(try server.call("list_apps", app: nil)))?["screen_locked"] as? Bool != true, "The screen is locked: unlock it to run the live test.")

    // Without any read before it, a press by name still reports what it changed.
    let pressed = parseLine(textOf(try server.call("press", ["name": "press me"]))) ?? [:]
    #expect((pressed["state"] as? Object)?["changed"] as? Bool == true, "\(pressed)")
    #expect(fixture.events("press").count == 1)

    // A whole form, a control that shows up later and one of three equal buttons, in one call.
    let plan = try server.plan([
      ["tool": "set_value", "name": "Plain", "value": "Warsaw"],
      ["tool": "press", "name": "Load Later"],
      ["tool": "press", "name": "Take Result"],
      ["tool": "press", "name": "No Such Button", "timeout": 0, "optional": true],
      ["tool": "press", "name": "Remove", "near": "Beta"],
      ["tool": "set_value", "role": "Slider", "value": "75"],
      ["tool": "type_text", "name": "Other", "text": "behind"],
      ["tool": "get_window_state", "window": "fixture other"],
    ])
    #expect(plan["completed"] as? Int == 8, "\(plan)")
    #expect(fixture.events("slider").last?["detail"] as? String == "75.0")
    #expect(fixture.events("other_text").last?["detail"] as? String == "behind")
    #expect(plan["failed"] == nil)
    // An element keeps its number through the plan, so its new value is told as a change of the same one.
    let updated = (plan["state"] as? Object)?["updated"] as? [String] ?? []
    #expect(updated.contains { $0.contains("Slider value=\"75\"") }, "\(plan)")
    _ = try until { fixture.events("result_taken").count == 1 ? true : nil }
    #expect(fixture.events("removed").map { $0["detail"] as? String } == ["remove-beta"])
    #expect(fixture.events("text").last?["detail"] as? String == "Warsaw")

    // The numbers of a window read inside a plan, which the reply shows, work in the next call.
    let shown = textOf(try server.call("run_actions", ["steps": [["tool": "press", "name": "Press Me"], ["tool": "get_window_state", "window": "Fixture Other", "full": true]] as [Object]]))
    let line = try #require(shown.split(separator: "\n").first { $0.contains("placeholder=\"Other\"") }, "\(shown)")
    let number = try #require(line.split(separator: " ").first.flatMap { Int($0) })
    _ = try server.call("set_value", ["element": number, "value": "again"])
    #expect(fixture.events("other_text").last?["detail"] as? String == "again")

    // Several that fit are listed rather than guessed at, and nothing is pressed.
    let several = try server.call("press", ["name": "Remove"])
    #expect(textOf(several).hasPrefix("ambiguous"), "\(textOf(several))")
    #expect(fixture.events("removed").count == 1)

    // A part of a name is only listed, and a control in another window is said to be there.
    let part = textOf(try server.call("press", ["name": "Press", "timeout": 0.5]))
    #expect(part.hasPrefix("not_found") && part.contains("\"Press Me\""), "\(part)")
    #expect(fixture.events("press").count == 2)
    let elsewhere = textOf(try server.call("set_value", ["name": "Other", "value": "there", "timeout": 0]))
    #expect(elsewhere.contains("Fixture Other"), "\(elsewhere)")
    #expect(fixture.events("other_text").last?["detail"] as? String == "there")

    // What is only drawn has no element and is found in the window's picture.
    let drawn = textOf(try server.call("press", ["name": "Canvas"]))
    #expect(drawn.contains("picture"), "\(drawn)")
    _ = try until { fixture.events("raw_click").count == 1 ? true : nil }

    // A plan stops at the first step that fails.
    let stopped = try server.plan([
      ["tool": "press", "name": "No Such Button", "timeout": 0], ["tool": "press", "name": "Press Me"],
    ])
    #expect((stopped["failed"] as? Object)?["step"] as? Int == 1, "\(stopped)")
    #expect(fixture.events("press").count == 2)
    #expect(try frontApp() != fixtureBundleId)
  }

  // An app that is open is used where it is. A dialog comes up over the other apps' windows by itself; what the user saw
  // of them shows again before the reply.
  @Test(.timeLimit(.minutes(1)))
  func keepsTheUsersWindowsOnTop() throws {
    let fixture = try Fixture()
    let server = try LiveServer()
    try #require(parseLine(textOf(try server.call("list_apps", app: nil)))?["screen_locked"] as? Bool != true, "The screen is locked: unlock it to run the live test.")
    let order = windowsInOrder(), before = picture()
    _ = try server.call("press", ["name": "Press Me"])
    #expect(windowsInOrder() == order)
    let plan = try server.plan([["tool": "press", "name": "Open Sheet"], ["tool": "press", "name": "Close Sheet"]])
    #expect(plan["completed"] as? Int == 2, "\(plan)")
    #expect(fixture.events("sheet_opened").count == 1)
    // The sheet comes up again when its animation ends, also after the reply.
    Thread.sleep(forTimeInterval: 0.6)
    #expect(covered(since: before) == 0)
  }

  // An app Backstage starts never shows, and works all the same.
  @Test(.timeLimit(.minutes(1)))
  func startsAppsHidden() throws {
    let fixture = try Fixture(isOpened: false)
    let server = try LiveServer()
    try #require(parseLine(textOf(try server.call("list_apps", app: nil)))?["screen_locked"] as? Bool != true, "The screen is locked: unlock it to run the live test.")
    let app = fixture.bundleId
    let watch = ScreenWatch()
    let answer = textOf(try server.call("launch_app", app: app)), started = parseLine(answer) ?? [:]
    #expect(started["hidden"] as? Bool == true, "\(answer)")
    _ = try until(timeout: 5) { fixture.events("ready").count == 1 ? true : nil }
    for (tool, arguments) in [("press", ["name": "Press Me"]), ("press", ["name": "Open Sheet"]), ("press", ["name": "Close Sheet"]),
                              ("set_value", ["name": "Plain", "value": "Warsaw"])] {
      let reply = textOf(try server.call(tool, arguments.merging(["window": "Fixture Main"]) { $1 }, app: app))
      #expect(parseLine(reply) != nil, "\(tool) \(arguments): \(reply)")
    }
    #expect(fixture.events("press").count == 1)
    #expect(fixture.events("sheet_opened").count == 1)
    #expect(fixture.events("text").last?["detail"] as? String == "Warsaw")
    #expect(parseLine(textOf(try server.call("launch_app", app: app)))?["already_running"] as? Bool == true)
    // What is only drawn takes a click at a point, which a hidden app never gets, so the agent is told to show it.
    let drawn = textOf(try server.call("press", ["name": "Canvas", "window": "Fixture Main"], app: app))
    #expect(drawn.hasPrefix("point_covered") && drawn.contains("shown"), "\(drawn)")
    #expect(watch.stop().isEmpty)
    #expect(try frontApp() != app)
  }

  // An app that is not running is started by looking at it, and shows as little as with launch_app.
  @Test(.timeLimit(.minutes(1)))
  func readingStartsTheApp() throws {
    let fixture = try Fixture(isOpened: false)
    let server = try LiveServer()
    let watch = ScreenWatch()
    let read = textOf(try server.call("get_window_state", ["window": "Fixture Main"], app: fixture.bundleId))
    #expect(read.contains("Press Me") && read.contains("was not running, so it was started"), "\(read)")
    #expect(!textOf(try server.call("get_window_state", ["full": true], app: fixture.bundleId)).contains("was not running"))
    #expect(watch.stop().isEmpty)
    #expect(try frontApp() != fixture.bundleId)
  }

  // The routes of a locked screen, in a development build that acts as if it were locked, so the Mac stays usable. It
  // has the grants of the terminal that runs the test.
  @Test(.timeLimit(.minutes(4)), .enabled(if: AXIsProcessTrusted() && CGPreflightScreenCaptureAccess(), "The terminal needs Accessibility and Screen Recording"))
  func worksFromPicturesWhileLocked() throws {
    // The installed app does this by itself after an update; for a new development build it takes up to a minute.
    try run(appBinary, ["--warm-recognition"])
    let fixture = try Fixture()
    let home = TemporaryHome()
    let helper = try RealHelper(home: home, "--locked")
    defer { withExtendedLifetime(helper) {} }
    let server = try LiveServer(home: home)

    let read = try server.read(["window": "Fixture Main"])
    #expect(read.contains("screen=locked") && read.contains("\"Press Me\" "), "\(read)")
    let pressed = parseLine(textOf(try server.call("press", ["name": "Press Me"]))) ?? [:]
    #expect((pressed["state"] as? Object)?["changed"] as? Bool == true, "\(pressed)")
    #expect(fixture.events("press").count == 1)

    let plan = try server.plan([
      ["tool": "press", "name": "Load Later"], ["tool": "press", "name": "Take Result"], ["tool": "press", "name": "Remove", "near": "Beta"],
      ["tool": "click_at", "name": "Plain"], ["tool": "type_text", "text": "Warsaw"], ["tool": "wait_for", "text": "Warsaw"],
      ["tool": "scroll", "name": "line 3", "direction": "down"],
    ])
    #expect(plan["completed"] as? Int == 7, "\(plan)")
    #expect(fixture.events("result_taken").count == 1)
    #expect(fixture.events("removed").map { $0["detail"] as? String } == ["remove-beta"])
    #expect(fixture.events("text").last?["detail"] as? String == "Warsaw")
    #expect(!fixture.events("scrolled").isEmpty)

    #expect(textOf(try server.call("press", ["name": "Remove"])).hasPrefix("ambiguous"))
    #expect(textOf(try server.call("set_value", ["name": "Plain", "value": "x"])).hasPrefix("screen_locked"))
    #expect(textOf(try server.call("press", ["element": 1])).hasPrefix("screen_locked"))
    // Which window is the main one cannot be told, whether the one named exists or not.
    for window in ["Fixture Main", "No Such Window"] {
      #expect(textOf(try server.call("press", ["menu": "Keep Document", "window": window])).hasPrefix("screen_locked"))
    }
    #expect(fixture.events("kept").isEmpty)
  }
}
