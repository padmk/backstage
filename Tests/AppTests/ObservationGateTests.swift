// A change report reads the app again for seconds after an action, so each of its reads passes the checks the request
// passed at its start: one the app may no longer be read for reports nothing it saw.

@testable import App
import ApplicationServices
import Darwin
import Foundation
import Testing

@Suite struct ObservationGateTests {
  private let before = Baseline(read: LastRead(request: [:], root: nil, lines: ["1 Window \"Secret\""], isPartial: false), isAgents: true, windows: "")

  // A refused report shows nothing, so a number must not come to stand for what only that report saw.
  @Test(arguments: [2, 3]) func aLateRefusalAfterALinkAcknowledgesNothing(refusedFrom: Int) throws {
    let pid = getpid(), session = AgentSession(), element = AXUIElementCreateApplication(pid)
    let app = AppIdentity(pid: pid, bundleId: "test.process", name: "Child", processStart: processStart(of: pid), path: nil)
    let old = ElementAttributes(values: [kAXTitleAttribute: "Row A" as NSString])
    let number = try #require(session.table.number(for: element, pid: pid, shownToAgent: true, attributes: old))
    let baseline = Baseline(read: LastRead(request: [:], root: nil, lines: ["\(number) Row \"A\""], isPartial: false), isAgents: true, windows: "")
    var checks = 0
    let report = observeChange(
      app: app, session: session, watch: nil, before: baseline, didNothing: true, link: element,
      checkRefusal: { _, _, _ in checks += 1; return checks >= refusedFrom ? "cancelled" : nil },
      readWindow: { _, _, _, _ in
        let tree = RenderedTree(lines: ["\(number) Row \"B\""], partialReason: nil, fingerprints: [number: fingerprint(of: element)], cutAtLimit: false)
        return WindowRead(header: "", tree: tree, root: nil, mayBeOld: false)
      },
      readWindows: { _ in "" })
    // try?: the assertion below checks that a withheld fingerprint still fails the lookup.
    let accepted = (try? session.table.element(number, pid: pid)) != nil
    #expect(accepted == (report["unknown"] == nil))
  }

  // Never available to agents, as an app the user excludes meanwhile is.
  @Test func anAppAgentsMayNotUseIsNotReadForTheReport() {
    let app = AppIdentity(pid: getpid(), bundleId: "", name: "Gone", processStart: processStart(of: getpid()), path: nil)
    let report = observeChange(app: app, session: AgentSession(), watch: nil, before: before)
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
    let report = withCurrentConnection(connection) { observeChange(app: app, session: AgentSession(), watch: nil, before: before) }
    #expect((report["reason"] as? String)?.hasPrefix("Changes cannot be reported: expired") == true)
    // The action ran, so the reason never says the request was not run.
    #expect((report["reason"] as? String)?.contains("not run") == false)
  }

  // An unchanged action must take only one complete read, even if unrelated text changes on screen meanwhile.
  @Test func unchangedActionExitsAfterOneCompleteReadEvenWhenUnrelatedTextChanges() {
    let app = AppIdentity(pid: getpid(), bundleId: "test.process", name: "Child", processStart: processStart(of: getpid()), path: nil)
    var reads = 0
    let report = observeChange(
      app: app, session: AgentSession(), watch: nil, before: before, didNothing: true,
      checkRefusal: { _, _, _ in nil },
      readWindow: { _, _, _, _ in
        reads += 1
        let tree = RenderedTree(lines: ["1 Window \"Secret\"", "  2 StaticText value=\"tick \(reads)\""], partialReason: nil, fingerprints: [:], cutAtLimit: false)
        return WindowRead(header: "", tree: tree, root: nil, mayBeOld: false)
      },
      readWindows: { _ in "" }
    )
    #expect(reads == 1)
    #expect(report["changed"] as? Bool == true)
    #expect(report["added"] as? [String] == ["2 StaticText value=\"tick 1\""])
  }
}
