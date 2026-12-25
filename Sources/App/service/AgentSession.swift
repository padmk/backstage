// What the app keeps for one agent's session: its element numbers, its last reads and the apps it used.

import ApplicationServices
import Foundation
import HelperLink
import Synchronization

// Outlives a connection, so a reconnecting server keeps its element numbers and reads.
// Unchecked: the apps used, the reads, the written fields and the client's name are read and written holding `lock`, the connection
// count and the time it fell to none holding the session registry's lock, and the element table guards itself.
final class AgentSession: @unchecked Sendable {
  let lock = NSLock()
  // Apps this session has used, so Activity records each app once per session rather than every action.
  var usedApps = Set<String>()
  let table = ElementTable()
  var lastReads: [pid_t: LastRead] = [:]
  // The field each app's last action wrote in, where Return right after it is meant to go.
  var writtenFields: [pid_t: AXUIElement] = [:]
  // The window each app's last action worked in, where its result shows also when it is not the one in front.
  var actedWindows: [pid_t: CGWindowID] = [:]
  // What select_text left in each app, for the text that comes next.
  var selections: [pid_t: LeftSelection] = [:]
  // The process each pid last served in this session, which its element numbers and last read came from.
  var servedProcesses: [pid_t: ProcessStart] = [:]
  var clientName: String?
  // Whether the agent was told that the user is away, which its next foreground request may rest on.
  var wasToldScreenIsFree = false
  // The dialogs of macOS on the screen that the agent has heard of.
  var toldDialogs = Set<String>()
  // Guarded by the lock of the session registry.
  let isEphemeral: Bool
  var attachedConnections = 0
  var detachedAt = Date()

  init(isEphemeral: Bool = false) {
    self.isEphemeral = isEphemeral
  }
}

// Where the element numbers of sessions from `backstage call` begin. A caller there does not notice that the helper
// restarted and forgot its session, so every range is handed out once, over all runs of the helper: a number from before
// then names nothing rather than another element.
enum SharedSessionNumbers {
  private static let rangeSize = 10_000
  // So numbers stay short; by then no agent holds one from the first range.
  private static let ranges = 100_000
  // How many ranges were handed out without the file.
  private static let turn = Mutex(0)

  static func next() -> Range<Int> { next(in: Configuration.stateHome + "/element-range") }

  static func next(in path: String) -> Range<Int> {
    turn.withLock { withoutFile in
      let kept = FileManager.default.fileExists(atPath: path)
        // try?: a file that cannot be read says nothing about the ranges already used.
        ? (try? String(contentsOfFile: path, encoding: .utf8)).flatMap { Int($0) } : 0
      var range = (kept ?? unusedRange(&withoutFile)) % ranges + 1
      do {
        try writePrivateFile(Data(String(range).utf8), to: path)
      } catch {
        // The next run would hand out the same one again.
        range = unusedRange(&withoutFile) % ranges + 1
      }
      let start = range * rangeSize + 1
      return start..<(start + rangeSize)
    }
  }

  // By the clock, so another run of the helper takes another one.
  private static func unusedRange(_ taken: inout Int) -> Int {
    taken += 1
    return Int(Date().timeIntervalSince1970) + taken
  }
}
