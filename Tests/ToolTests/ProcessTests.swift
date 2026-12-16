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
