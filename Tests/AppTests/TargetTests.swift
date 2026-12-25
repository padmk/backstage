// Finding a control by what it says, over plain nodes and places instead of a live window.

@testable import App
import ApplicationServices
import Foundation
import Testing

private struct Item {
  let depth: Int
  let role: String
  let text: String
  var frame = CGRect.zero
  var editable = false
  var value: String?
  var pressable: Bool?
}

private func finder(_ items: [Item]) -> TargetFinder {
  let element = AXUIElementCreateSystemWide()
  let nodes = items.map { item in
    TreeNode(element: element, depth: item.depth, role: item.role, subrole: nil, names: item.text.isEmpty ? [] : [item.text], value: item.value,
             enabled: true, editable: item.editable, actions: item.pressable ?? (item.role == "AXButton") ? ["AXPress"] : [])
  }
  return TargetFinder(nodes: nodes) { items[$0].frame }
}

@Suite struct TargetTests {
  private let window = Item(depth: 0, role: "AXWindow", text: "Save")

  @Test func aControlWinsOverTextAndTheWindowThatSayTheSame() {
    let found = finder([window, Item(depth: 1, role: "AXStaticText", text: "Save"), Item(depth: 1, role: "AXButton", text: "Save")])
    #expect(found.find(TargetQuery(name: "save"), for: .press) == .one(2))
  }

  @Test func theWholeNameWinsOverAPartOfALongerOne() {
    let found = finder([Item(depth: 0, role: "AXButton", text: "Save As…"), Item(depth: 0, role: "AXButton", text: "Save")])
    #expect(found.find(TargetQuery(name: "Save"), for: .press) == .one(1))
    #expect(found.find(TargetQuery(name: "Save As..."), for: .press) == .one(0))
  }

  // Acting on a part of a name presses "Delete All" when "Delete" has gone, or is not there yet.
  @Test func aPartOfANameIsACandidateAndNeverActedOn() {
    let found = finder([Item(depth: 0, role: "AXButton", text: "Delete All"), Item(depth: 0, role: "AXButton", text: "Save As…"), Item(depth: 0, role: "AXStaticText", text: "Total: 12")])
    #expect(found.find(TargetQuery(name: "Delete"), for: .press) == .none(closest: [0]))
    #expect(found.find(TargetQuery(name: "Delete", role: "Button"), for: .any) == .none(closest: [0]))
    #expect(found.find(TargetQuery(name: "as"), for: .press) == .none(closest: [1]))
    #expect(found.find(TargetQuery(name: "Save As"), for: .press) == .one(1))
    // Reading changes nothing.
    #expect(found.find(TargetQuery(name: "Total"), for: .read) == .one(2))
  }

  // A web page tells the label as a text of its own beside the field it also names.
  @Test func readingWhatALabelAndItsFieldAreBothCalledReadsTheField() {
    let form = finder([
      Item(depth: 0, role: "AXStaticText", text: "", frame: CGRect(x: 0, y: 0, width: 40, height: 20), value: "Notes "),
      Item(depth: 0, role: "AXTextArea", text: "Notes", frame: CGRect(x: 45, y: 0, width: 200, height: 40), editable: true, value: "first line"),
    ])
    #expect(form.find(TargetQuery(name: "Notes"), for: .read) == .one(1))
    // Qt gives its labels identifiers.
    let label = TreeNode(element: AXUIElementCreateSystemWide(), depth: 0, role: "AXStaticText", subrole: nil, names: ["Window.QLabel"], value: "Notes",
                         enabled: true, editable: false, actions: [], identifier: "Window.QLabel")
    let field = TreeNode(element: AXUIElementCreateSystemWide(), depth: 0, role: "AXTextArea", subrole: nil, names: ["Notes", "Window.QTextEdit"], value: "first line",
                         enabled: true, editable: true, actions: [], identifier: "Window.QTextEdit")
    #expect(TargetFinder(nodes: [label, field]) { _ in .zero }.find(TargetQuery(name: "Notes"), for: .read) == .one(1))
    let two = finder([Item(depth: 0, role: "AXTextArea", text: "Notes", editable: true), Item(depth: 0, role: "AXTextArea", text: "Notes", editable: true)])
    #expect(two.find(TargetQuery(name: "Notes"), for: .read) == .several([0, 1]))
  }

  @Test func dotsInPlaceOfAPasswordAreNoOtherValue() {
    #expect(isMasked("•••••••", for: "hunter2"))
    #expect(!isMasked("•••", for: "hunter2") && !isMasked("hunter", for: "hunter2") && !isMasked("", for: "") && !isMasked("••", for: "••"))
  }

  @Test func whatAFieldHoldsIsNotItsName() {
    let form = finder([
      Item(depth: 0, role: "AXTextField", text: "Subject", frame: CGRect(x: 0, y: 0, width: 200, height: 20), editable: true, value: "Name"),
      Item(depth: 0, role: "AXStaticText", text: "Name", frame: CGRect(x: 0, y: 100, width: 60, height: 20)),
      Item(depth: 0, role: "AXTextField", text: "", frame: CGRect(x: 70, y: 100, width: 200, height: 20), editable: true),
    ])
    #expect(form.find(TargetQuery(name: "Name"), for: .edit) == .one(2))
    #expect(form.find(TargetQuery(name: "Name"), for: .press) == .one(1))
    // Finder shows the names of its rows in fields.
    let list = finder([Item(depth: 0, role: "AXRow", text: ""), Item(depth: 1, role: "AXTextField", text: "", value: "notes.txt")])
    #expect(list.find(TargetQuery(name: "notes.txt"), for: .press) == .one(1))
    #expect(list.find(TargetQuery(name: "notes.txt"), for: .edit) == .none(closest: [1]))
  }

  @Test func aLabelNamesOnlyAFieldBesideOrBelowIt() {
    let label = Item(depth: 0, role: "AXStaticText", text: "Notes", frame: CGRect(x: 0, y: 0, width: 60, height: 20))
    func field(_ x: CGFloat, _ y: CGFloat) -> Item { Item(depth: 0, role: "AXTextField", text: "", frame: CGRect(x: x, y: y, width: 200, height: 20), editable: true) }
    for near in [field(70, 0), field(0, 30), field(300, 2)] { #expect(finder([label, near]).find(TargetQuery(name: "Notes"), for: .edit) == .one(1)) }
    for far in [field(0, 300), field(900, 0), field(0, -30), field(200, 30)] { #expect(finder([label, far]).find(TargetQuery(name: "Notes"), for: .edit) == .none(closest: [0])) }
    let field = field(70, 0), slider = Item(depth: 0, role: "AXSlider", text: "", frame: CGRect(x: 70, y: 0, width: 200, height: 20))
    #expect(finder([label, field, slider]).find(TargetQuery(name: "Notes", role: "TextField"), for: .edit) == .one(1))
    #expect(finder([label, slider]).find(TargetQuery(name: "Notes", role: "TextField"), for: .edit) == .none(closest: [0]))
    // The button beside a field is no label of it.
    let send = Item(depth: 0, role: "AXButton", text: "Notes", frame: label.frame)
    #expect(finder([send, field]).find(TargetQuery(name: "Notes"), for: .edit) == .none(closest: [0]))
  }

  @Test func aFieldIsFoundByTheLabelBesideIt() {
    let found = finder([
      Item(depth: 0, role: "AXWindow", text: "Form"),
      Item(depth: 1, role: "AXStaticText", text: "Name:", frame: CGRect(x: 0, y: 0, width: 60, height: 20)),
      Item(depth: 1, role: "AXTextField", text: "", frame: CGRect(x: 70, y: 0, width: 200, height: 20), editable: true),
      Item(depth: 1, role: "AXStaticText", text: "City:", frame: CGRect(x: 0, y: 30, width: 60, height: 20)),
      Item(depth: 1, role: "AXTextField", text: "", frame: CGRect(x: 70, y: 30, width: 200, height: 20), editable: true),
    ])
    #expect(found.find(TargetQuery(name: "Name"), for: .edit) == .one(2))
    #expect(found.find(TargetQuery(name: "City"), for: .edit) == .one(4))
  }

  // Where the label stands above its field, the field above the label is as close but belongs to another label.
  @Test func aLabelNamesTheFieldBelowItNotTheOneAbove() {
    let found = finder([
      Item(depth: 0, role: "AXStaticText", text: "Name", frame: CGRect(x: 0, y: 0, width: 60, height: 20)),
      Item(depth: 0, role: "AXTextField", text: "", frame: CGRect(x: 0, y: 25, width: 200, height: 20), editable: true),
      Item(depth: 0, role: "AXStaticText", text: "City", frame: CGRect(x: 0, y: 50, width: 60, height: 20)),
      Item(depth: 0, role: "AXTextField", text: "", frame: CGRect(x: 0, y: 75, width: 200, height: 20), editable: true),
    ])
    #expect(found.find(TargetQuery(name: "City"), for: .edit) == .one(3))
  }

  private var rows: [Item] {
    [
      Item(depth: 0, role: "AXTable", text: ""),
      Item(depth: 1, role: "AXRow", text: "", frame: CGRect(x: 0, y: 0, width: 300, height: 20)),
      Item(depth: 2, role: "AXStaticText", text: "Milk", frame: CGRect(x: 0, y: 0, width: 60, height: 20)),
      Item(depth: 2, role: "AXButton", text: "Delete", frame: CGRect(x: 200, y: 0, width: 60, height: 20)),
      Item(depth: 1, role: "AXRow", text: "", frame: CGRect(x: 0, y: 20, width: 300, height: 20)),
      Item(depth: 2, role: "AXStaticText", text: "Bread", frame: CGRect(x: 0, y: 20, width: 60, height: 20)),
      Item(depth: 2, role: "AXButton", text: "Delete", frame: CGRect(x: 200, y: 20, width: 60, height: 20)),
    ]
  }

  @Test func severalThatFitAreNeverGuessedAt() {
    #expect(finder(rows).find(TargetQuery(name: "Delete"), for: .press) == .several([3, 6]))
  }

  @Test func nearPicksTheOneInTheSameRow() {
    #expect(finder(rows).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .one(6))
    #expect(finder(rows).find(TargetQuery(name: "Delete", near: "Butter"), for: .press) == .none(closest: []))
  }

  // The only Delete button left belongs to Milk, whether Bread is gone or only lost its button.
  // One Remove button that acts on what is chosen, while the plan's Beta has yet to show.
  @Test func nearSomethingThatIsNotThereNamesNothing() {
    let detail = [Item(depth: 0, role: "AXStaticText", text: "Alpha"), Item(depth: 0, role: "AXButton", text: "Remove")]
    #expect(finder(detail).find(TargetQuery(name: "Remove", near: "Beta"), for: .press).indices.isEmpty)
    #expect(finder(detail).find(TargetQuery(name: "Remove", near: "Alpha"), for: .press) == .one(1))
  }

  @Test func nearHoldsWithOneCandidateToo() {
    #expect(finder(Array(rows.prefix(4))).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .none(closest: []))
    #expect(finder(Array(rows.prefix(6))).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .none(closest: [5]))
    #expect(finder(Array(rows.prefix(4))).find(TargetQuery(name: "Delete", near: "Milk"), for: .press) == .one(3))
    // A search for Bread above the list says nothing about which row is Bread's.
    let search = Item(depth: 0, role: "AXTextField", text: "", editable: true, value: "Bread")
    #expect(finder([search] + rows.prefix(6)).find(TargetQuery(name: "Delete", near: "Bread"), for: .press).indices.isEmpty)
    #expect(finder([search] + rows.prefix(4)).find(TargetQuery(name: "Delete", near: "Bread"), for: .press).indices.isEmpty)
    #expect(finder([Item(depth: 0, role: "AXStaticText", text: "Groceries")] + rows.prefix(4)).find(TargetQuery(name: "Delete", near: "Groceries"), for: .press) == .one(4))
    let own = finder([Item(depth: 0, role: "AXButton", text: "Delete Milk"), Item(depth: 0, role: "AXButton", text: "Delete Bread")])
    #expect(own.find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .one(1))
  }

  @Test func nearMeansWholeWordsAndOneRow() {
    let similar = rows.map { Item(depth: $0.depth, role: $0.role, text: $0.text == "Bread" ? "Breadcrumbs" : $0.text, frame: $0.frame) }
    #expect(finder(similar).find(TargetQuery(name: "Delete", near: "Bread"), for: .press).indices.isEmpty)
    let longer = rows.map { Item(depth: $0.depth, role: $0.role, text: $0.text == "Bread" ? "Rye Bread" : $0.text, frame: $0.frame) }
    #expect(finder(longer).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .one(6))
    // Both rows fit, and the wider text standing closer to its button decides nothing.
    let both = rows.map { item in
      let text = ["Milk": "Bread rolls", "Bread": "Rye Bread"][item.text] ?? item.text
      return Item(depth: item.depth, role: item.role, text: text, frame: text == "Bread rolls" ? item.frame.insetBy(dx: -20, dy: 0) : item.frame)
    }
    #expect(finder(both).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .several([3, 6]))
    let all = finder([Item(depth: 0, role: "AXButton", text: "Don't Delete Bread")])
    #expect(all.find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .none(closest: [0]))
  }

  @Test func nearTellsWordsWithOtherSignsApart() {
    func found(_ near: String, in row: String) -> Bool {
      let items = [Item(depth: 0, role: "AXRow", text: ""), Item(depth: 1, role: "AXStaticText", text: row), Item(depth: 1, role: "AXButton", text: "Delete")]
      return !finder(items).find(TargetQuery(name: "Delete", near: near), for: .press).indices.isEmpty
    }
    #expect(found("a.b@example.com", in: "Account a.b@example.com, active"))
    #expect(!found("a+b@example.com", in: "Account a.b@example.com, active"))
    #expect(!found("C++", in: "Course in C"))
  }

  @Test func nearReachesTheEndOfALongList() {
    let long = (0..<200).flatMap { row -> [Item] in
      let place = CGRect(x: 0, y: row * 20, width: 60, height: 20)
      return [Item(depth: 1, role: "AXCell", text: ""), Item(depth: 2, role: "AXStaticText", text: "Item \(row).", frame: place),
              Item(depth: 2, role: "AXButton", text: "Delete", frame: place.offsetBy(dx: 200, dy: 0))]
    }
    #expect(finder(long).find(TargetQuery(name: "Delete", near: "Item 187."), for: .press) == .one(187 * 3 + 2))
    // A web list without cells is told apart by the places alone.
    let flat = long.filter { $0.role != "AXCell" }.map { Item(depth: 1, role: $0.role, text: $0.text, frame: $0.frame) }
    #expect(finder(flat).find(TargetQuery(name: "Delete", near: "Item 187."), for: .press) == .one(187 * 2 + 1))
  }

  // The only Delete button belongs to Milk, however the list is built: of cells, flat, or of groups.
  @Test func nearNeverReachesIntoAnotherRowOfAnyList() {
    func items(_ container: String?, bread: Bool) -> [Item] {
      ["Milk", "Bread"].enumerated().flatMap { row, text -> [Item] in
        let place = CGRect(x: 0, y: row * 20, width: 60, height: 20), depth = container == nil ? 1 : 2
        return (container.map { [Item(depth: 1, role: $0, text: "", frame: CGRect(x: 0, y: row * 20, width: 300, height: 20))] } ?? [])
          + [Item(depth: depth, role: "AXStaticText", text: text, frame: place)]
          + (row == 0 || bread ? [Item(depth: depth, role: "AXButton", text: "Delete", frame: place.offsetBy(dx: 200, dy: 0))] : [])
      }
    }
    for container in ["AXCell", nil, "AXGroup"] {
      let query = TargetQuery(name: "Delete", near: "Bread")
      #expect(finder(items(container, bread: false)).find(query, for: .press).indices.isEmpty, "\(container ?? "flat")")
      #expect(finder(items(container, bread: false)).find(TargetQuery(name: "Delete", near: "Milk"), for: .press).indices.count == 1)
      let both = items(container, bread: true)
      #expect(finder(both).find(query, for: .press) == .one(both.count - 1), "\(container ?? "flat")")
    }
    // However much stands between a text and its button.
    let many = (0..<40).map { Item(depth: 1, role: "AXImage", text: "", frame: CGRect(x: 70 + $0 * 2, y: 0, width: 2, height: 20)) }
    var wide = items(nil, bread: false)
    wide.insert(contentsOf: many, at: 1)
    #expect(finder(wide).find(TargetQuery(name: "Delete", near: "Bread"), for: .press).indices.isEmpty)
    // One button for what a text above it says, with nothing like that text beside the button.
    let detail = [Item(depth: 0, role: "AXStaticText", text: "Network", frame: CGRect(x: 0, y: 0, width: 80, height: 28)),
                  Item(depth: 0, role: "AXStaticText", text: "Connected", frame: CGRect(x: 0, y: 40, width: 80, height: 16)),
                  Item(depth: 0, role: "AXButton", text: "Reset", frame: CGRect(x: 200, y: 40, width: 60, height: 16))]
    #expect(finder(detail).find(TargetQuery(name: "Reset", near: "Network"), for: .press) == .one(2))
  }

  @Test func aLabelThatSaysBothKeepsItsSignsAndOrder() {
    func find(_ label: String, _ name: String, _ near: String) -> TargetMatch {
      finder([Item(depth: 0, role: "AXButton", text: label)]).find(TargetQuery(name: name, near: near), for: .press)
    }
    #expect(find("Delete C", "Delete", "C++").indices.isEmpty)
    #expect(find("Delete C++", "Delete", "C").indices.isEmpty)
    #expect(find("Delete C++", "Delete", "C++") == .one(0))
    #expect(find("C-, Delete", "Delete", "C").indices.isEmpty)
    #expect(find("Bread - Delete", "Delete", "Bread") == .one(0))
    #expect(find("Delete Rye Bread", "Delete", "Bread Rye").indices.isEmpty)
    #expect(find("Delete Bread Bread", "Delete", "Bread").indices.isEmpty)
    for label in ["Bread, Delete", "Delete “Bread”…", "Delete: Bread"] { #expect(find(label, "Delete", "Bread") == .one(0), "\(label)") }
  }

  // How deep a row's parts lie says nothing about which of the two is meant.
  @Test func twoRowsThatFitAreBothListedAtAnyDepth() {
    var items = rows
    items[2] = Item(depth: 2, role: "AXStaticText", text: "Bread", frame: items[2].frame)
    items.insert(Item(depth: 2, role: "AXGroup", text: "", frame: items[4].frame), at: 5)
    items[6] = Item(depth: 3, role: "AXStaticText", text: "Bread", frame: items[6].frame)
    items[7] = Item(depth: 3, role: "AXButton", text: "Delete", frame: items[7].frame)
    #expect(finder(items).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .several([3, 7]))
    // Also when the first has no part of its own around it.
    let flat = [Item(depth: 1, role: "AXStaticText", text: "Bread", frame: items[2].frame), Item(depth: 1, role: "AXButton", text: "Delete", frame: items[3].frame),
                Item(depth: 1, role: "AXGroup", text: ""), Item(depth: 2, role: "AXStaticText", text: "Bread", frame: items[6].frame),
                Item(depth: 2, role: "AXButton", text: "Delete", frame: items[7].frame)]
    #expect(finder([Item(depth: 0, role: "AXGroup", text: "")] + flat).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .several([2, 5]))
    // A heading over the list that says the same decides nothing.
    let heading = [Item(depth: 0, role: "AXGroup", text: ""), Item(depth: 1, role: "AXStaticText", text: "Bread")]
    let list = rows.map { Item(depth: $0.depth + 1, role: $0.role, text: $0.text, frame: $0.frame) }
    #expect(finder(heading + list).find(TargetQuery(name: "Delete", near: "Bread"), for: .press) == .one(8))
  }

  @Test func aBlankTargetIsRefusedAndABlankPlaceIsNone() {
    for key in ["name", "role", "near"] {
      #expect { try requireSaidTarget(["text": "a", key: " "], prefix: "") } throws: { ($0 as? HelperError)?.code == "invalid_request" }
    }
    #expect(TargetQuery(["name": "Delete", "near": " "])?.near == nil)
  }

  @Test func aRowAndTheTextInItAreOneThing() {
    let found = finder([Item(depth: 0, role: "AXRow", text: "Inbox"), Item(depth: 1, role: "AXCell", text: "Inbox"), Item(depth: 2, role: "AXStaticText", text: "Inbox")])
    #expect(found.find(TargetQuery(name: "Inbox"), for: .press) == .one(2))
    #expect(found.find(TargetQuery(name: "Inbox"), for: .any) == .one(0))
  }

  @Test func aRoleNarrowsAndAMissTellsWhatIsClose() {
    let found = finder([Item(depth: 0, role: "AXLink", text: "Open"), Item(depth: 0, role: "AXButton", text: "Open"), Item(depth: 0, role: "AXButton", text: "Close window")])
    #expect(found.find(TargetQuery(name: "Open", role: "button"), for: .press) == .one(1))
    #expect(found.find(TargetQuery(name: "Minimize window"), for: .press) == .none(closest: [2]))
  }
}

@Suite struct NamelessTargetTests {
  private let found = finder([Item(depth: 0, role: "AXButton", text: "OK"), Item(depth: 0, role: "AXSlider", text: ""), Item(depth: 0, role: "AXStaticText", text: "Volume")])

  @Test func aControlWithoutANameIsFoundByItsRole() {
    #expect(found.find(TargetQuery(name: "", role: "Slider"), for: .edit) == .one(1))
    // "Button" as a name must not turn into any button.
    #expect(found.find(TargetQuery(name: "Slider"), for: .edit) == .none(closest: []))
    #expect(found.find(TargetQuery(name: "Slider", role: "Slider"), for: .edit) == .one(1))
    #expect(found.find(TargetQuery(name: "Balance", role: "Slider"), for: .edit) == .none(closest: []))
    #expect(TargetQuery(["role": "Slider"])?.name.isEmpty == true)
    #expect(TargetQuery(["near": "Volume"]) == nil)
  }

  @Test func aWindowIsFoundByNumberOrTitle() throws {
    let titles = ["Inbox", "Draft: Trip", "Draft: Bill"]
    #expect(try windowIndex(nil, titles: titles) == 0)
    #expect(try windowIndex(2, titles: titles) == 2)
    #expect(try windowIndex(3, titles: titles) == nil)
    // A number no Int holds is not the front window.
    #expect(try windowIndex(1e300, titles: titles) == nil)
    #expect(try windowIndex("inbox", titles: titles) == 0)
    #expect(try windowIndex("trip", titles: titles) == 1)
    #expect(try windowIndex("Sent", titles: titles) == nil)
    #expect(throws: HelperError.self) { try windowIndex("Draft", titles: titles) }
    helperError("ambiguous") { try windowIndex("Untitled", titles: ["Untitled", "Untitled", "Untitled 2"]) as Any }
  }
}

@Suite struct CompactReportTests {
  @Test func aChangedElementIsToldOnce() {
    let state = compact(["changed": true, "added": ["3 CheckBox \"Dark\" value=\"1\"", "9 Button \"New\""], "removed": ["3 CheckBox \"Dark\" value=\"0\"", "5 Row \"Old\""]])
    #expect(state["updated"] as? [String] == ["3 CheckBox \"Dark\" value=\"1\""])
    #expect(state["added"] as? [String] == ["9 Button \"New\""])
    #expect(state["removed"] as? [String] == ["5 Row \"Old\""])
  }

  @Test func titleBarButtonsAreNoChange() {
    let state = compact(["changed": true, "added": ["53 Button(ZoomButton) [Press]"], "removed": ["26 Button(FullScreenButton) [Press,ZoomWindow]"]])
    #expect(state["changed"] as? Bool == false)
    #expect(state["added"] == nil && state["removed"] == nil)
  }
}

@Suite struct CutReadTests {
  // A read ends at its limit, so a line added at the top pushes one out at the end, which is no removal.
  @Test func whatALimitPushesOutIsNotAChange() {
    let before = ["1 Text \"a\"", "2 Text \"b\"", "3 Text \"c\""]
    let after = ["4 Text \"new\"", "1 Text \"a\"", "2 Text \"b\""]
    let trimmed = trimmingCutEnds(before: before, after: after)
    #expect(trimmed.before == Array(before.prefix(2)))
    #expect(trimmed.after == after)
  }

  // A row out of view may say the same, so one found in a shortened list is checked against the whole of it.
  @Test func onlyAMatchInAShortenedListIsLookedUpInAllRows() {
    let found = finder([Item(depth: 0, role: "AXWindow", text: ""), Item(depth: 1, role: "AXButton", text: "Open"), Item(depth: 1, role: "AXTable", text: ""),
                        Item(depth: 2, role: "AXRow", text: ""), Item(depth: 3, role: "AXStaticText", text: "Report")])
    #expect(!found.mayBeInUnreadRow(.one(1), lists: [2]))
    #expect(found.mayBeInUnreadRow(.one(4), lists: [2]))
    #expect(found.mayBeInUnreadRow(.none(closest: []), lists: [2]))
    #expect(!found.mayBeInUnreadRow(.one(4), lists: []))
  }

  // Labels and buttons in one line without a gap: a label names what follows it.
  @Test func nearTakesWhatFollowsTheLabelInALineWithoutGaps() {
    let line = finder([
      Item(depth: 0, role: "AXStaticText", text: "Alpha ", frame: CGRect(x: 0, y: 0, width: 40, height: 20)), Item(depth: 0, role: "AXButton", text: "Remove", frame: CGRect(x: 40, y: 0, width: 60, height: 20)),
      Item(depth: 0, role: "AXStaticText", text: "Beta ", frame: CGRect(x: 100, y: 0, width: 40, height: 20)), Item(depth: 0, role: "AXButton", text: "Remove", frame: CGRect(x: 140, y: 0, width: 60, height: 20)),
    ])
    #expect(line.find(TargetQuery(name: "Remove", near: "Beta"), for: .press) == .one(3))
  }

  @Test func aTextThatDoesNotKnowItsRowIsPressedAsTheRow() {
    let found = finder([Item(depth: 0, role: "AXWindow", text: ""), Item(depth: 1, role: "AXOutline", text: ""), Item(depth: 2, role: "AXRow", text: ""),
                        Item(depth: 3, role: "AXCell", text: ""), Item(depth: 4, role: "AXStaticText", text: "Row 40"),
                        Item(depth: 4, role: "AXButton", text: "Remove"), Item(depth: 1, role: "AXStaticText", text: "Title")])
    #expect(found.rowIfDetached(4) { _ in true } == 2)
    #expect(found.rowIfDetached(4) { _ in false } == 4)
    #expect(found.rowIfDetached(5) { _ in true } == 5)
    #expect(found.rowIfDetached(6) { _ in true } == 6)
  }

  // Repeated label/field and near lookups memoize each node's frame (including nil misses) within one finder.
  @Test func frameLookupIsMemoizedPerFinder() {
    let element = AXUIElementCreateSystemWide()
    var nodes: [TreeNode] = [TreeNode(element: element, depth: 0, role: "AXWindow", subrole: nil, names: ["Form"], value: nil, enabled: true, editable: false, actions: [])]
    var boxes: [CGRect?] = [CGRect(x: 0, y: 0, width: 600, height: 1000)]
    for row in 0..<20 {
      let y = CGFloat(row * 30)
      nodes.append(TreeNode(element: element, depth: 1, role: "AXStaticText", subrole: nil, names: ["Amount"], value: nil, enabled: true, editable: false, actions: []))
      boxes.append(row == 0 ? nil : CGRect(x: 0, y: y, width: 60, height: 20))
      nodes.append(TreeNode(element: element, depth: 1, role: "AXTextField", subrole: nil, names: [], value: nil, enabled: true, editable: true, actions: []))
      boxes.append(CGRect(x: 70, y: y, width: 200, height: 20))
    }
    var calls: [Int: Int] = [:]
    let search = TargetFinder(nodes: nodes) { index in
      calls[index, default: 0] += 1
      return boxes[index]
    }
    _ = search.find(TargetQuery(name: "Amount"), for: .edit)
    #expect(!calls.isEmpty)
    #expect(calls.values.allSatisfy { $0 == 1 }, "Expected at most one frame lookup per node, got \(calls)")
  }
}
