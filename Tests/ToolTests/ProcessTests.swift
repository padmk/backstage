// Programs the command runs end within their time: one that ignores SIGTERM is killed, and one whose output a process
// it started keeps open does not hold the command.

import Foundation
import Testing
@testable import Tool

@Suite(.timeLimit(.minutes(1))) struct ProcessTests {
  @Test func aProgramThatIgnoresTermIsKilledAtItsTimeLimit() throws {
    let started = Date()
    #expect(throws: HelperFailure.self) {
      try runProcess("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 0.1; done"], timeout: 0.5)
    }
    #expect(Date().timeIntervalSince(started) < 8)
  }

  @Test func outputKeptOpenByAProcessItStartedEndsTheWait() throws {
    let started = Date()
    #expect {
      try runProcess("/bin/sh", ["-c", "sleep 6 & echo done"], timeout: 30)
    } throws: { ($0 as? HelperFailure)?.message.contains("kept its output open") == true }
    #expect(Date().timeIntervalSince(started) < 5)
  }

  @Test func aProgramThatEndsAtOnceIsSeenToEnd() throws {
    let result = try runProcess("/bin/echo", ["hello"], timeout: 10)
    #expect(result.output == "hello\n")
    #expect(result.status == 0)
  }
}

// A hint such as `backstage setup` after `brew upgrade` must run this build, which Homebrew reaches through a script
// on PATH, not a link; a hint that runs another build leaves the mismatch it was printed for.
@Suite struct CommandHintTests {
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backstage-hint-\(UUID().uuidString)").path

  private func make(_ relative: String, _ text: String) throws -> String {
    let path = folder + "/" + relative
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
  }

  @Test func aHomebrewWrapperOrALinkLeadsToThisCommand() throws {
    defer { try? FileManager.default.removeItem(atPath: folder) } // try?: a leftover temporary folder harms nothing.
    let own = try make("Cellar/libexec/Backstage.app/Contents/Helpers/backstage", "binary")
    _ = try make("brew/backstage", "#!/bin/bash\nexec \"\(own)\" \"$@\"\n")
    #expect(commandHint(own: own, searchPath: folder + "/empty:" + folder + "/brew") == "backstage")
    try FileManager.default.createDirectory(atPath: folder + "/linked", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: folder + "/linked/backstage", withDestinationPath: folder + "/brew/backstage")
    #expect(commandHint(own: own, searchPath: folder + "/linked") == "backstage")
    try FileManager.default.createSymbolicLink(atPath: folder + "/direct", withDestinationPath: (own as NSString).deletingLastPathComponent)
    #expect(commandHint(own: own, searchPath: folder + "/direct") == "backstage")
  }

  @Test func anotherBuildFirstOnPathOrNoneGivesTheFullPath() throws {
    defer { try? FileManager.default.removeItem(atPath: folder) } // try?: a leftover temporary folder harms nothing.
    let own = try make("new/Backstage.app/Contents/Helpers/backstage", "binary")
    let old = try make("old/Backstage.app/Contents/Helpers/backstage", "binary")
    _ = try make("first/backstage", "#!/bin/bash\nexec \"\(old)\" \"$@\"\n")
    _ = try make("second/backstage", "#!/bin/bash\nexec \"\(own)\" \"$@\"\n")
    #expect(commandHint(own: own, searchPath: folder + "/first:" + folder + "/second") == own)
    #expect(commandHint(own: own, searchPath: folder + "/nothing") == own)
    // A script that only mentions the path does not run it.
    _ = try make("echo/backstage", "#!/bin/bash\necho \"\(own)\"\n")
    #expect(commandHint(own: own, searchPath: folder + "/echo") == own)
  }
}

@Suite struct MCPRegistrationTests {
  @Test func claudeKeepsUsingItsOlderFile() throws {
    let home = TemporaryHome(), folder = home.path + "/.claude"
    func file(_ custom: String? = nil) -> String { MCPRegistration.claudeConfig(home: home.path, folder: custom).path }
    #expect(file() == home.path + "/.claude.json")
    #expect(file("") == home.path + "/.claude.json")
    #expect(file(folder) == folder + "/.claude.json")
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try Data().write(to: URL(fileURLWithPath: folder + "/.config.json"))
    #expect(file() == home.path + "/.claude.json")
    try Data("{}".utf8).write(to: URL(fileURLWithPath: folder + "/.config.json"))
    #expect(file() == folder + "/.config.json")
    #expect(file(folder) == folder + "/.config.json")
  }

  @Test func claudeChecksTheUserEntryAndLeavesItsOptionsAlone() throws {
    let home = TemporaryHome()
    let file = URL(fileURLWithPath: home.path + "/.claude.json")
    func registration() -> MCPRegistration { .claude(in: file, name: "backstage", executable: "/app") }
    #expect(registration() == .missing)
    try Data(#"{"projects":{"local":{"mcpServers":{"backstage":{}}}}}"#.utf8).write(to: file)
    #expect(registration() == .missing)
    try Data(#"{"mcpServers":{"backstage":{"type":"stdio","command":"/app","args":["mcp"],"env":{"X":"1"}}}}"#.utf8).write(to: file)
    #expect(registration() == .current)
    try Data(#"{"mcpServers":{"backstage":{"command":"/old","args":["mcp"]}}}"#.utf8).write(to: file)
    #expect(registration() == .replace)
    try Data("{".utf8).write(to: file)
    #expect(registration() == .missing)
  }

  @Test func codexDistinguishesAbsenceFromAnUnreadableRegistration() throws {
    func registration(_ output: String, error: String = "") throws -> MCPRegistration {
      try .codex(ProcessOutput(status: error.isEmpty ? 0 : 1, output: output, errors: error), executable: "/app")
    }
    #expect(try registration(#"{"name":"backstage","enabled":true,"transport":{"type":"stdio","command":"/app","args":["mcp"]}}"#) == .current)
    #expect(try registration(#"{"name":"backstage","enabled":false}"#) == .disabled)
    #expect(try registration(#"{"name":"backstage","transport":{"command":"/app","args":["other"]}}"#) == .missing)
    #expect(try registration("", error: "Error: No MCP server named 'backstage' found.") == .missing)
    #expect(throws: (any Error).self) { try registration("", error: "Could not open configuration") }
    #expect(throws: (any Error).self) { try registration("invalid") }
  }
}
