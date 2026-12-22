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
    let session = AgentSession()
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

  // An agent writes a plan with what its numbers stood for then; the app may show another row in the same element by
  // the time a later step uses one, and a read inside the plan must not hide that.
  @Test func aReadInsideAPlanDoesNotRenameWhatThePlanMeans() throws {
    let pid = getpid(), table = ElementTable()
    let element = AXUIElementCreateApplication(pid)
    let shownBefore = ElementAttributes(values: [kAXTitleAttribute: "Row A" as NSString]), now = ElementAttributes(values: [:])
    let number = try #require(table.number(for: element, pid: pid, shownToAgent: true, attributes: shownBefore))
    try table.guardingNumbers {
      #expect(table.number(for: element, pid: pid, shownToAgent: true, attributes: now) == number)
      helperError("stale_element") { try table.element(number, pid: pid) }
      // What a step finds by name is what it found.
      table.markFound(number)
      _ = try table.element(number, pid: pid)
      table.beginStep()
      helperError("stale_element") { try table.element(number, pid: pid) }
    }
    // The plan's reply showed the read, so the number stands for that from now on.
    _ = try table.element(number, pid: pid)
  }

  // One session can run a plan in each of two apps at once.
  @Test func aPlanThatStartsLaterKeepsWhatItsOwnNumbersMean() throws {
    let pid = getpid(), table = ElementTable()
    let element = AXUIElementCreateApplication(pid)
    let shownBefore = ElementAttributes(values: [kAXTitleAttribute: "Row A" as NSString]), now = ElementAttributes(values: [:])
    let isRunning = DispatchSemaphore(value: 0), mayEnd = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
    // Unchecked: the table guards itself, and both threads only call it.
    nonisolated(unsafe) let shared = table
    Thread.detachNewThread {
      shared.guardingNumbers {
        isRunning.signal()
        mayEnd.wait()
      }
      ended.signal()
    }
    isRunning.wait()
    let number = try #require(table.number(for: element, pid: pid, shownToAgent: true, attributes: shownBefore))
    table.guardingNumbers {
      #expect(table.number(for: element, pid: pid, shownToAgent: true, attributes: now) == number)
      helperError("stale_element") { try table.element(number, pid: pid) }
      mayEnd.signal()
      ended.wait()
      helperError("stale_element") { try table.element(number, pid: pid) }
    }
  }

  @Test func aRangeThatCannotBeKeptIsNotHandedOutAgain() throws {
    let folder = try TemporaryFolder().path
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    // The folder is made anew above and only takes space.
    defer { try? FileManager.default.removeItem(atPath: folder) }
    try "not a number".write(toFile: folder + "/damaged", atomically: true, encoding: .utf8)
    #expect(SharedSessionNumbers.next(in: folder + "/damaged") != 10_001..<20_001)
    let first = SharedSessionNumbers.next(in: folder + "/missing/element-range"), second = SharedSessionNumbers.next(in: folder + "/missing/element-range")
    #expect(first != 10_001..<20_001 && first != second)
  }

  @Test func numbersAPlanShowedLastAfterIt() throws {
    let pid = getpid(), table = ElementTable()
    let shown = AXUIElementCreateApplication(pid), hidden = AXUIElementCreateSystemWide()
    let none = ElementAttributes(values: [:])
    let numbers = table.holdingNumbers(of: pid) {
      (table.number(for: shown, pid: pid, shownToAgent: true, attributes: none), table.number(for: hidden, pid: pid, shownToAgent: false, attributes: none))
    }
    _ = try table.element(try #require(numbers.0), pid: pid)
    let other = try #require(numbers.1)
    helperError("unknown_element") { try table.element(other, pid: pid) }
  }

  @Test func eachRunNumbersSharedSessionsFromARangeOfItsOwn() throws {
    let path = try TemporaryFolder().path + "/element-range"
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    // The folder is made anew above and only takes space.
    defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
    let ranges = (0..<50).map { _ in SharedSessionNumbers.next(in: path) }
    #expect(ranges[0] == 10_001..<20_001)
    #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
    // A session that uses up its range goes on in the next one nobody had.
    let table = ElementTable(), other = ElementTable()
    table.startNew { 7..<8 }
    other.startNew { SharedSessionNumbers.next(in: path) }
    let none = ElementAttributes(values: [:])
    #expect(other.number(for: AXUIElementCreateSystemWide(), pid: 1, shownToAgent: true, attributes: none) == ranges[49].upperBound)
    #expect(table.number(for: AXUIElementCreateSystemWide(), pid: 1, shownToAgent: true, attributes: none) == 7)
    #expect(table.number(for: AXUIElementCreateApplication(getpid()), pid: 1, shownToAgent: true, attributes: none) == 7)
  }
}
