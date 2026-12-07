// Element numbers and the last read of an app are kept by pid, so they hold only for the process they came from.

@testable import App
import ApplicationServices
import Darwin
import Testing

@Suite struct ProcessBoundStateTests {
  @Test func aPidThatWentToAnotherProcessKeepsNoNumbersOrLastRead() throws {
    let pid = getpid()
    let first = AppIdentity(pid: pid, bundleId: "test.process", name: "First", processStart: ProcessStart(seconds: 1, microseconds: 0), path: nil)
    let second = AppIdentity(pid: pid, bundleId: "test.process", name: "Second", processStart: ProcessStart(seconds: 2, microseconds: 0), path: nil)
    let session = ApprovalSession()
    serve(first, in: session)
    let element = AXUIElementCreateApplication(pid)
    let number = try #require(session.table.number(for: element, pid: pid, shownToAgent: true, attributes: ElementAttributes(values: [:])))
    session.lastReads[pid] = LastRead(request: [:], root: nil, lines: ["\(number) Application"], isPartial: false)

    // The same process again keeps both.
    serve(first, in: session)
    #expect(session.lastReads[pid] != nil)
    _ = try session.table.element(number, pid: pid)

    serve(second, in: session)
    #expect(session.lastReads[pid] == nil)
    #expect { try session.table.element(number, pid: pid) } throws: { ($0 as? HelperError)?.code == "unknown_element" }
    // The element met again gets a new number, never the old one.
    let again = try #require(session.table.number(for: element, pid: pid, shownToAgent: true, attributes: ElementAttributes(values: [:])))
    #expect(again != number)
  }
}
