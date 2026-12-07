// A change report reads the app again for seconds after an action, so each of its reads passes the checks the request
// passed at its start: one the app may no longer be read for reports nothing it saw.

@testable import App
import Darwin
import Foundation
import Testing

@Suite struct ObservationGateTests {
  private func sessionWithLastRead(pid: pid_t) -> ApprovalSession {
    let session = ApprovalSession()
    session.lastReads[pid] = LastRead(request: [:], root: nil, lines: ["1 Window \"Secret\""], isPartial: false)
    return session
  }

  // Never available to agents, as the user removing an app from the list makes it not approved.
  @Test func anAppAgentsMayNotUseIsNotReadForTheReport() {
    let app = AppIdentity(pid: getpid(), bundleId: "", name: "Gone", processStart: processStart(of: getpid()), path: nil)
    let report = observeChange(app: app, session: sessionWithLastRead(pid: app.pid), watch: nil)
    #expect(report["unknown"] as? Bool == true)
    #expect((report["reason"] as? String)?.hasPrefix("Changes cannot be reported: not_allowed") == true)
    #expect(report["added"] == nil)
  }

  @Test func aRequestPastItsDeadlineReadsNothingMore() throws {
    var descriptors: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { throw TestFailure("socketpair failed") }
    let connection = Connection(descriptor: descriptors[0])
    defer {
      connection.close()
      close(descriptors[0])
      close(descriptors[1])
    }
    connection.begin(generation: 0, id: "1", deadline: Date().addingTimeInterval(-1))
    let app = AppIdentity(pid: getpid(), bundleId: "test.process", name: "Child", processStart: processStart(of: getpid()), path: nil)
    let report = withCurrentConnection(connection) { observeChange(app: app, session: sessionWithLastRead(pid: app.pid), watch: nil) }
    #expect((report["reason"] as? String)?.hasPrefix("Changes cannot be reported: expired") == true)
    // The action ran, so the reason never says the request was not run.
    #expect((report["reason"] as? String)?.contains("not run") == false)
  }
}
