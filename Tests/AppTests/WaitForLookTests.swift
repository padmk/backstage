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

  // The other tools take a role in each of these spellings, so a control must not count as gone for one of them.
  @Test func aRoleFitsHoweverItIsWritten() {
    let element = AXUIElementCreateSystemWide()
    let nodes = [("AXButton", nil, "Save"), ("AXTextField", "AXSearchField", "Find")].map { role, subrole, name in
      TreeNode(element: element, depth: 0, role: role, subrole: subrole, names: [name], value: nil, enabled: true, editable: false, actions: [])
    }
    let tree = RenderedTree(lines: ["1 Button \"Save\"", "2 TextField(SearchField) \"Find\""], nodes: nodes)
    for role in ["Button", "AXButton", "button"] { #expect(lineSaying("Save", role: role, in: tree) == tree.lines[0], "\(role)") }
    for role in ["TextField", "text field", "AXTextField", "SearchField"] { #expect(lineSaying("Find", role: role, in: tree) == tree.lines[1], "\(role)") }
    #expect(lineSaying("Save", role: "PopUpButton", in: tree) == nil)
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
    // What the agent did there may have shown before the wait began.
    #expect(OlderWindows([7, 8], actedIn: 7).isNews(7) && !OlderWindows([7, 8], actedIn: 7).isNews(8))
    var read = OlderWindows([7])
    read.note(7, says: false)
    #expect(read.isNews(7))
  }

  // What a look without the text means: only a read that was whole, new and not left open by a picture shows that it is gone.
  @Test func missingTextIsGoneOnlyWhenNothingLeavesItOpen() {
    func judge(gone: Bool = true, _ picture: PictureLook? = nil, misses: Int = 0, saysNothing: Bool = false, isOld: Bool = false, isComplete: Bool = true) -> String {
      switch judgeMissing(gone: gone, picture: picture, pictureMisses: misses, saysNothing: saysNothing, isOld: isOld, isComplete: isComplete) {
      case .shown: "shown"
      case .absent: "absent"
      case .missedOnce: "missed once"
      case .unsure(let note, let seen): (seen ? "seen, " : "") + (note == oldTreeNote ? "old" : String(note.prefix(15)))
      }
    }
    #expect(judge() == "absent")
    #expect(judge(isComplete: false) == "The app answere")
    #expect(judge(isOld: true, isComplete: false) == "old")
    #expect(judge(.nothing, misses: 1) == "missed once")
    #expect(judge(.nothing, misses: 2) == "absent")
    #expect(judge(.unknown, saysNothing: true) == "This view shows")
    #expect(judge(.unknown) == "absent")
    // While it is waited to come, a missing picture leaves nothing open.
    #expect(judge(gone: false, .nothing, misses: 1) == "absent")
    #expect(judge(gone: false, .unknown, saysNothing: true) == "absent")
    #expect(judge(gone: false, isOld: true) == "old")
  }

  // Front and secondary-window looks keep each other's stable numbers instead of churning them every poll.
  @Test func alternatingFrontAndOtherWindowLooksKeepBothSets() throws {
    let pid = getpid()
    let table = ElementTable()
    let read = ElementAttributes(values: [kAXRoleAttribute: "AXButton" as AnyObject])
    var tracker = WaitNumberTracker()

    let frontEl = AXUIElementCreateApplication(pid)
    let beforeFront = table.nextFreeNumber
    let frontNum = try #require(table.number(for: frontEl, pid: pid, shownToAgent: false, attributes: read))
    tracker.settle(RenderedTree(lines: ["\(frontNum) Button"]), phase: .front, shownLine: nil, mintedFrom: beforeFront, pid: pid, table: table)

    let otherEl = AXUIElementCreateSystemWide()
    let beforeOther = table.nextFreeNumber
    let otherNum = try #require(table.number(for: otherEl, pid: pid, shownToAgent: false, attributes: read))
    tracker.settle(RenderedTree(lines: ["\(otherNum) Button"]), phase: .otherWindows, shownLine: nil, mintedFrom: beforeOther, pid: pid, table: table)

    // Both elements remain known (stale because test elements return no AX attrs, never unknown_element).
    #expect { try table.element(frontNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }
    #expect { try table.element(otherNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }

    // Next front look keeps the secondary element too, and only retires an element once gone from both phases.
    let beforeFront2 = table.nextFreeNumber
    tracker.settle(RenderedTree(lines: ["\(frontNum) Button"]), phase: .front, shownLine: nil, mintedFrom: beforeFront2, pid: pid, table: table)
    #expect { try table.element(otherNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }

    let beforeOther2 = table.nextFreeNumber
    tracker.settle(RenderedTree(lines: []), phase: .otherWindows, shownLine: nil, mintedFrom: beforeOther2, pid: pid, table: table)
    #expect { try table.element(otherNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "unknown_element" }
    #expect { try table.element(frontNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }
  }

  // Concurrent connection B reading another window (or viewing a wait-minted element) in the same session must never
  // lose its element numbers when connection A's wait_for settles its next look.
  @Test func concurrentSharedSessionReadsSurviveWaitLooks() throws {
    let pid = getpid()
    let table = ElementTable()
    let read = ElementAttributes(values: [kAXRoleAttribute: "AXButton" as AnyObject])
    var tracker = WaitNumberTracker()

    let waitEl = AXUIElementCreateApplication(pid)
    let beforeFirst = table.nextFreeNumber
    let waitNum = try #require(table.number(for: waitEl, pid: pid, shownToAgent: false, attributes: read))
    tracker.settle(RenderedTree(lines: ["\(waitNum) Button"]), phase: .front, shownLine: nil, mintedFrom: beforeFirst, pid: pid, table: table)

    // Between connection A's looks, connection B reads a different element AND sees waitEl with shownToAgent: true.
    let peerEl = AXUIElementCreateSystemWide()
    let peerNum = try #require(table.number(for: peerEl, pid: pid, shownToAgent: true, attributes: read))
    _ = table.number(for: waitEl, pid: pid, shownToAgent: true, attributes: read)

    // Connection A's next look sees neither element, yet both stay because B was shown them.
    let beforeSecond = table.nextFreeNumber
    tracker.settle(RenderedTree(lines: []), phase: .front, shownLine: nil, mintedFrom: beforeSecond, pid: pid, table: table)
    #expect { try table.element(peerNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }
    #expect { try table.element(waitNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }

    // Inside holdingNumbers (as in run_actions), an unshown element stays alive until the group finishes.
    let groupEl = AXUIElementCreateApplication(pid + 1000)
    var groupNum = 0
    table.holdingNumbers(of: pid) {
      let beforeGroup = table.nextFreeNumber
      groupNum = table.number(for: groupEl, pid: pid, shownToAgent: false, attributes: read) ?? 0
      tracker.settle(RenderedTree(lines: []), phase: .front, shownLine: nil, mintedFrom: beforeGroup, pid: pid, table: table)
      #expect { try table.element(groupNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "stale_element" }
    }
    #expect { try table.element(groupNum, pid: pid) } throws: { ($0 as? HelperError)?.code == "unknown_element" }
  }
}
