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
