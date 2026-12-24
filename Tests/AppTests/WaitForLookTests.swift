// What the looks of wait_for leave in the element table: the numbers of what the last look saw, the shown line as
// that look saw its element, and nothing earlier looks gave to elements that are gone.

@testable import App
import ApplicationServices
import Darwin
import Testing

@Suite struct WaitForLookTests {
  @Test func looksKeepWhatTheySawAndGiveUpWhatIsGone() throws {
    let pid = getpid()
    let table = ElementTable()
    // The agent read the element as a button; it says something else now, so its number is stale until a reply
    // shows the agent the element as it is.
    let element = AXUIElementCreateApplication(pid)
    let read = ElementAttributes(values: [kAXRoleAttribute: "AXButton" as AnyObject])
    let number = try #require(table.number(for: element, pid: pid, shownToAgent: true, attributes: read))
    #expect { try table.element(number, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }

    // The wait starts; its first look meets the element and a new one, and shows the agent the element's line.
    let mintedFrom = table.nextFreeNumber
    let other = AXUIElementCreateSystemWide()
    let otherNumber = try #require(table.number(for: other, pid: pid, shownToAgent: false, attributes: read))
    _ = table.number(for: element, pid: pid, shownToAgent: false)
    var tree = RenderedTree(lines: ["\(number) Application", "\(otherNumber) Button"])
    tree.fingerprints = [number: fingerprint(of: element), otherNumber: fingerprint(from: read)]
    settleLook(tree, shownLine: tree.lines[0], mintedFrom: mintedFrom, pid: pid, table: table)
    _ = try table.element(number, pid: pid)
    // Still in the table: a stale element is known, only no longer as it was read, as this test's elements answer no
    // attributes.
    #expect { try table.element(otherNumber, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }

    // The same window looked at again gives out no new number.
    let before = table.nextFreeNumber
    #expect(table.number(for: other, pid: pid, shownToAgent: false, attributes: read) == otherNumber)
    settleLook(tree, shownLine: nil, mintedFrom: mintedFrom, pid: pid, table: table)
    #expect(table.nextFreeNumber == before)

    // A look where the new element is gone gives up its number; the agent's number stays.
    settleLook(RenderedTree(lines: ["\(number) Application"]), shownLine: nil, mintedFrom: mintedFrom, pid: pid, table: table)
    #expect { try table.element(otherNumber, pid: pid) } throws: { ($0 as? HelperError)?.code == "unknown_element" }
    _ = try table.element(number, pid: pid)
  }

  // A window that was there before counts only once it was seen without the text, which one missed look at its picture is not.
  @Test func anOlderWindowIsNewsOnceItWasSeenWithoutTheText() {
    var others = OlderWindows([7])
    #expect(others.isNews(8))
    #expect(!others.isNews(nil))
    others.note(7, says: true, looksNeeded: 2)
    others.note(7, says: false, looksNeeded: 2)
    #expect(!others.isNews(7))
    others.note(7, says: true, looksNeeded: 2)
    others.note(7, says: false, looksNeeded: 2)
    #expect(!others.isNews(7))
    others.note(7, says: false, looksNeeded: 2)
    #expect(others.isNews(7))
    var read = OlderWindows([7])
    read.note(7, says: false)
    #expect(read.isNews(7))
  }
}
