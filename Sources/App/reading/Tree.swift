// Renders a window as lines of numbered elements, and reports what an action changed.

import AppKit
import ApplicationServices

let defaultMaxElements = 800
let treeDeadlineSeconds: TimeInterval = 10
private let maxDepth = 60
private let silentContainers: Set<String> = ["AXGroup", "AXSplitGroup", "AXLayoutArea", "AXUnknown"]

let usedUpNumbers = "this session has given out every element number of its range; start a new session"

struct RenderedTree {
  var lines: [String]
  var partialReason: String?
  // What each numbered element was when this tree was rendered.
  var fingerprints: [Int: [String?]] = [:]
  // What each line's element says and is, in the order of the lines.
  var nodes: [TreeNode] = []
  // Partial only because it holds as many elements as asked for: what it holds is right and in order.
  var cutAtLimit = false
  // Lists show only their rows in view, by the index of the line.
  var shortLists = Set<Int>()
}

// The rows of a long list that are in view or selected, and how many it has. Nil for a short list and for one that does
// not say which rows it shows. Besides being long to read, rows out of view cost the app: AppKit builds each row's view
// anew whenever one is asked about, and gets slower each time (200 rows took from 0.8 to 18 s on macOS 27.3.1).
func rowsInView(of element: AXUIElement, role: String) -> (shown: Set<AXUIElement>, all: Set<AXUIElement>)? {
  guard let names = longLists[role], let all = attribute(element, names.all) as? [AXUIElement], all.count > shortListRows,
        let visible = attribute(element, names.visible) as? [AXUIElement], !visible.isEmpty || role == kAXListRole else { return nil }
  // The lists of a page are part of its text; one of AppKit scrolls on its own, as the columns of a panel for saving do, of
  // which most are out of view themselves.
  if role == kAXListRole, elementAttribute(element, kAXParentAttribute).flatMap({ stringAttribute($0, kAXRoleAttribute) }) != kAXScrollAreaRole { return nil }
  let shown = Set(visible).union(attribute(element, names.selected) as? [AXUIElement] ?? [])
  return all.count - shown.count > shortListRows ? (shown, Set(all)) : nil
}

private let rowNames = (all: kAXRowsAttribute, visible: kAXVisibleRowsAttribute, selected: kAXSelectedRowsAttribute)
private let longLists = [kAXTableRole: rowNames, kAXOutlineRole: rowNames,
                         kAXListRole: (all: kAXChildrenAttribute, visible: kAXVisibleChildrenAttribute, selected: kAXSelectedChildrenAttribute)]
private let shortListRows = 20

// FNV-1a over the UTF-8 bytes, the same in every run.
private func digest(_ text: String) -> String {
  var hash: UInt32 = 2_166_136_261
  for byte in text.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
  return String(hash, radix: 16)
}

// A label or value as a line shows it. A cut one says how long it is, so the agent reads the rest with read_text,
// and carries a digest of all of it, so a change past the visible part still changes the line.
func quoted(_ text: String, lengthKey: String) -> String {
  let shown = "\"\(clamped(text))\""
  return isClamped(text) ? shown + " \(lengthKey)=\(text.utf16.count) digest=\(digest(text))" : shown
}

private func shortName(_ name: String) -> String {
  name.hasPrefix("AX") ? String(name.dropFirst(2)) : name
}

// AppKit gives a custom action's name as "Name:Copy", "Target:…" and "Selector:…" on three lines; only the first says anything.
func shownAction(_ name: String) -> String {
  let first = name.split(whereSeparator: \.isNewline).first.map(String.init) ?? name
  return first.hasPrefix("Name:") ? String(first.dropFirst(5)) : shortName(first)
}

// Whether a field shows only dots in place of what was put into it.
func isMasked(_ shown: String?, for text: String) -> Bool {
  guard let shown, !shown.isEmpty, shown != text else { return false }
  return shown.allSatisfy { "•●".contains($0) } && [text.count, text.utf16.count].contains(shown.count)
}

// A text field whose app does not say what kind it is may hold a password, so it counts as one.
func isSecureField(role: String?, subrole: AttributeRead) -> Bool {
  switch subrole {
  case .value(let name): name as? String == "AXSecureTextField"
  case .absent: false
  // AXUnknown is also what the tree calls an element whose role could not be read.
  case .unreadable: role == nil || role == "AXUnknown" || role == kAXTextFieldRole
  }
}

private func isSecureField(_ attributes: ElementAttributes, role: String) -> Bool {
  isSecureField(role: role, subrole: attributes.read(kAXSubroleAttribute) ?? .absent)
}

private func node(for element: AXUIElement, attributes: ElementAttributes, role: String, depth: Int, actionNames: [String], editable: Bool) -> TreeNode {
  let subrole = attributes.string(kAXSubroleAttribute)
  let value = isSecureField(attributes, role: role) ? nil : attributes.string(kAXValueAttribute)
  let names = [attributes.string(kAXTitleAttribute), attributes.string(kAXDescriptionAttribute),
               attributes.string(kAXPlaceholderValueAttribute), attributes.string(kAXIdentifierAttribute)].compactMap { $0 }
  return TreeNode(element: element, depth: depth, role: role, subrole: subrole, names: names, value: value, enabled: attributes.bool(kAXEnabledAttribute) != false,
                  editable: editable, actions: actionNames, identifier: attributes.string(kAXIdentifierAttribute))
}

private func line(attributes: ElementAttributes, role: String, number: Int, depth: Int, actionNames: [String], editable: Bool, opens: Bool) -> String {
  let subrole = attributes.string(kAXSubroleAttribute)
  let isSecure = isSecureField(attributes, role: role)
  var text = String(repeating: "  ", count: depth) + "\(number) \(shortName(role))"
  if let subrole, subrole != "AXUnknown", !isSecure { text += "(\(shortName(subrole)))" }
  if let label = attributes.string(kAXTitleAttribute) ?? attributes.string(kAXDescriptionAttribute) {
    text += " " + quoted(label, lengthKey: "label_length")
  }
  if isSecure {
    text += " secure"
  } else {
    let raw = attributes.value(kAXValueAttribute)
    if let full = raw as? String, !full.isEmpty {
      text += " value=" + quoted(full, lengthKey: "length")
    } else if let value = describeValue(raw) {
      text += " value=\"\(value)\""
    }
  }
  if let placeholder = attributes.string(kAXPlaceholderValueAttribute) { text += " placeholder=\"\(clamped(placeholder))\"" }
  if let identifier = attributes.string(kAXIdentifierAttribute) { text += " id=\"\(clamped(identifier))\"" }
  if attributes.bool(kAXEnabledAttribute) == false { text += " disabled" }
  // Every cell of an AppKit table answers that it has the focus.
  if attributes.bool(kAXFocusedAttribute) == true, role != kAXCellRole { text += " focused" }
  if attributes.bool(kAXSelectedAttribute) == true { text += " selected" }
  if let expanded = attributes.bool(kAXExpandedAttribute), expanded || opens { text += expanded ? " expanded" : " collapsed" }
  if editable { text += " editable" }
  if !actionNames.isEmpty { text += " [\(actionNames.map(shownAction).joined(separator: ","))]" }
  return text
}

// Pages answer that every element is collapsed, also a plain text, but list the attribute only for one that opens.
private let neverOpen: Set<String> = [kAXStaticTextRole, kAXTextFieldRole, kAXTextAreaRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXSliderRole, kAXImageRole,
                                      "AXWebArea", "AXHeading"]

private func canOpen(_ element: AXUIElement, role: String) -> Bool {
  guard !neverOpen.contains(role) else { return false }
  var names: CFArray?
  // An element that does not list its attributes is taken at its word.
  guard AXUIElementCopyAttributeNames(element, &names) == .success, let list = names as? [String] else { return true }
  return list.contains(kAXExpandedAttribute)
}

func visibleActions(_ offered: [String], element: AXUIElement, role: String, reader: MenuReader) -> [String] {
  guard !offered.isEmpty else { return [] }
  do {
    let blocked = try reader.activationBlock(element, role: role) != nil
    // Every element of a page can be scrolled to, which acting on it does anyway.
    return offered.filter { !isShowMenuAction($0) && $0 != "AXScrollToVisible" && (!blocked || $0 == kAXCancelAction) }
  } catch {
    // An app too slow to describe the control: advertise only dismissal.
    return offered.filter { $0 == kAXCancelAction }
  }
}

// `attributesOf` reads an element; the tests pass a stand-in.
func renderTree(roots: [AXUIElement], pid: pid_t, table: ElementTable, maxElements: Int, shownToAgent: Bool,
                seconds: TimeInterval = treeDeadlineSeconds, allRows: Bool = false,
                attributesOf: (AXUIElement) -> ElementAttributes = { ElementAttributes(of: $0) }) -> RenderedTree {
  var tree = RenderedTree(lines: [], partialReason: nil)
  let deadline = cappedDeadline(Date().addingTimeInterval(seconds))
  // An element that lists itself or an ancestor among its children, as apps do while the screen is locked, is
  // shown once.
  var visited = Set<AXUIElement>()
  // The rest is still read, so that one such element does not hide what comes after it.
  var missesChildren = false
  let connection = currentConnection()

  func visit(_ element: AXUIElement, depth: Int) {
    guard tree.partialReason == nil else { return }
    guard visited.insert(element).inserted else { return }
    guard tree.lines.count < maxElements else {
      tree.partialReason = "limit of \(maxElements) elements; find a part with query, or read a subtree with root"
      tree.cutAtLimit = true
      return
    }
    // A long list takes seconds, which nobody waits for any more.
    guard connection?.stopCause == nil else {
      tree.partialReason = "the request was stopped"
      return
    }
    guard Date() < deadline else {
      tree.partialReason = "time limit; the app is slow or the tree is large"
      return
    }
    // Every limit marks the tree partial, so a text that is missing below it does not pass for gone.
    guard depth <= maxDepth else {
      tree.partialReason = "depth limit of \(maxDepth) levels; read a deeper subtree with root"
      return
    }

    let attributes = attributesOf(element)
    if attributes.appStoppedAnswering {
      tree.partialReason = "the app stopped answering"
      return
    }
    let kids = attributes.children
    let role = attributes.string(kAXRoleAttribute) ?? "AXUnknown"
    let reader = MenuReader(appName: "app", seconds: deadline.timeIntervalSinceNow).answering(from: attributes, of: element)
    let actionNames = visibleActions(actions(of: element) ?? [], element: element, role: role, reader: reader)

    // Containers that say nothing would only add noise.
    let says = attributes.string(kAXTitleAttribute) ?? attributes.string(kAXDescriptionAttribute)
    if silentContainers.contains(role), says == nil, actionNames.isEmpty, describeValue(attributes.value(kAXValueAttribute)) == nil {
      if attributes.childrenUnreadable { missesChildren = true }
      kids.forEach { visit($0, depth: depth) }
      return
    }

    guard let number = table.number(for: element, pid: pid, shownToAgent: shownToAgent, attributes: attributes) else {
      tree.partialReason = usedUpNumbers
      return
    }
    tree.fingerprints[number] = fingerprint(from: attributes)
    // Only an element that has a value can take a new one, and asking the others would cost a round trip each.
    let editable = attributes.value(kAXValueAttribute) != nil && isSettable(element, kAXValueAttribute)
    tree.lines.append(line(attributes: attributes, role: role, number: number, depth: depth, actionNames: actionNames, editable: editable,
                           opens: attributes.bool(kAXExpandedAttribute) == false && canOpen(element, role: role)))
    tree.nodes.append(node(for: element, attributes: attributes, role: role, depth: depth, actionNames: actionNames, editable: editable))
    if attributes.childrenUnreadable {
      // A text is told by its value. Reminders never gives what is below its heading "My Lists" (macOS 27.3.1).
      if attributes.string(kAXValueAttribute) == nil { missesChildren = true }
      return
    }
    // A list read on its own is read whole.
    if !allRows, depth > 0, let rows = rowsInView(of: element, role: role) {
      let index = tree.lines.count - 1
      tree.shortLists.insert(index)
      tree.lines[index] += " (\(rows.shown.count) of \(rows.all.count) rows, those in view; give it as root for all)"
      kids.filter { rows.shown.contains($0) || !rows.all.contains($0) }.forEach { visit($0, depth: depth + 1) }
      return
    }
    kids.forEach { visit($0, depth: depth + 1) }
  }

  roots.forEach { visit($0, depth: 0) }
  if missesChildren, tree.partialReason == nil { tree.partialReason = "the app did not give an element's children" }
  return tree
}

// MARK: Numbers that last

private struct NumberedLine {
  let depth: Int
  let number: Int
  let content: String
}

private func parse(_ line: String) -> NumberedLine? {
  let indent = line.prefix { $0 == " " }.count
  let rest = line.dropFirst(indent)
  guard let space = rest.firstIndex(of: " "), let number = Int(rest[..<space]) else { return nil }
  return NumberedLine(depth: indent / 2, number: number, content: String(rest[rest.index(after: space)...]))
}

// The index of what each entry lies in, from how deep the entries of a tree are.
func parentIndices(depths: [Int]) -> [Int?] {
  var stack: [Int] = []
  return depths.indices.map { index in
    while let top = stack.last, depths[top] >= depths[index] { stack.removeLast() }
    defer { stack.append(index) }
    return stack.last
  }
}

// Some apps, such as System Settings, hand out new elements for unchanged ones on every read, so the elements an
// agent was shown got new numbers and the old ones went stale. A newly numbered element takes back the number of
// the one it replaces, when nothing else could be meant: it has an identifier, its line and its parent are the
// same as in the last complete read of the same place, no other line there or among its new siblings says the
// same, and the old element no longer answers. Anything less certain keeps its new number.
func carryNumbers(_ tree: inout RenderedTree, previous: [String], mintedFrom: Int, table: ElementTable, pid: pid_t) {
  guard tree.partialReason == nil, table.nextFreeNumber > mintedFrom else { return }
  let before = previous.compactMap(parse)
  let beforeParents = parentIndices(depths: before.map(\.depth))
  var earlier: [String: [Int]] = [:]
  for (index, line) in before.enumerated() where line.content.contains(" id=\"") {
    let parent = beforeParents[index].map { before[$0].number } ?? 0
    earlier["\(parent)|\(line.content)", default: []].append(line.number)
  }
  var lines = tree.lines.compactMap(parse)
  guard lines.count == tree.lines.count else { return }
  let lineParents = parentIndices(depths: lines.map(\.depth))
  var siblings: [String: Int] = [:]
  for (index, line) in lines.enumerated() { siblings["\(lineParents[index] ?? -1)|\(line.content)", default: 0] += 1 }
  var used = Set(lines.map(\.number))
  for index in lines.indices {
    let line = lines[index]
    guard line.number >= mintedFrom, line.content.contains(" id=\""), siblings["\(lineParents[index] ?? -1)|\(line.content)"] == 1 else { continue }
    let parent = lineParents[index].map { lines[$0].number } ?? 0
    guard let candidates = earlier["\(parent)|\(line.content)"], candidates.count == 1, let old = candidates.first,
      !used.contains(old), table.carryNumber(old, over: line.number, pid: pid) else { continue }
    used.insert(old)
    tree.fingerprints[old] = tree.fingerprints.removeValue(forKey: line.number)
    lines[index] = NumberedLine(depth: line.depth, number: old, content: line.content)
    tree.lines[index] = String(repeating: "  ", count: line.depth) + "\(old) \(line.content)"
  }
}

// Open context menus are children of the app rather than of a window.
func openMenus(of application: AXUIElement) -> [AXUIElement] {
  ((attribute(application, kAXChildrenAttribute) as? [AXUIElement]) ?? []).filter {
    stringAttribute($0, kAXRoleAttribute) == "AXMenu"
  }
}

func hasModal(_ window: AXUIElement) -> Bool {
  if boolAttribute(window, "AXModal") { return true }
  let kids = (attribute(window, kAXChildrenAttribute) as? [AXUIElement]) ?? []
  return kids.contains { stringAttribute($0, kAXRoleAttribute) == "AXSheet" }
}

// The last read of an app in a session: what was asked, what it showed, and the element it started from, so a
// later read of the same place can report only what changed.
struct LastRead {
  var request: JSON
  var root: AXUIElement?
  var lines: [String]
  var isPartial: Bool
  // Partial only for its element limit.
  var cutAtLimit = false
  // When it was read, or last compared with.
  var at = Date()
  // The last report of a change listed only part of it, so the agent has not seen these lines in full.
  var reportedInPart = false

  private static let scopeKeys = ["window", "root", "menu_bar", "menu_extras", "max_elements"]

  // The same place: the same arguments and the same starting element, since window numbers follow window order.
  func covers(_ other: JSON, root otherRoot: AXUIElement?) -> Bool {
    let sameArguments = Self.scopeKeys.allSatisfy { key in
      switch (request[key], other[key]) {
      case (nil, nil): return true
      case let (first?, second?): return "\(first)" == "\(second)"
      default: return false
      }
    }
    guard sameArguments, let root, let otherRoot else { return false }
    return CFEqual(root, otherRoot)
  }
}

// The lines without their element numbers, in order.
func content(of lines: [String]) -> [String] {
  lines.map { line in
    guard let parsed = parse(line) else { return line }
    return String(repeating: "  ", count: parsed.depth) + parsed.content
  }
}

// The element number a line starts with.
func number(ofLine line: String) -> Int? { parse(line)?.number }

// Even when two rows say the same thing, their numbers can show that they switched places.
// Store positions in reverse so each match takes the earliest remaining one without shifting the rest.
func numberedLinesMoved(before: [String], after: [String]) -> Bool {
  var positions: [String: [Int]] = [:]
  for index in before.indices.reversed() { positions[before[index], default: []].append(index) }
  var last = -1
  for line in after {
    guard let index = positions[line]?.popLast() else { continue }
    if index < last { return true }
    last = index
  }
  return false
}

func linesReordered(before: [String], after: [String]) -> Bool {
  numberedLinesMoved(before: before, after: after) || contentMoved(before: content(of: before), after: content(of: after))
}

// A row can match only one occurrence of the same text on the other side.
private func takeOccurrence(_ text: String, from counts: inout [String: Int]) -> Bool {
  guard let left = counts[text], left > 0 else { return false }
  counts[text] = left - 1
  return true
}

// Rows can get new numbers, so check the order of the shared content independently of the numbers.
private func contentMoved(before: [String], after: [String]) -> Bool {
  if before == after { return false }
  let shared = Set(before).intersection(after)
  let old = before.filter(shared.contains)
  let new = after.filter(shared.contains)
  if old == new { return false }
  var counts: [String: Int] = [:]
  for text in old { counts[text, default: 0] += 1 }
  var common = 0
  for text in new where takeOccurrence(text, from: &counts) { common += 1 }
  // When every occurrence has a match, unequal lists must have moved. Only different counts of
  // repeated rows need a longest common subsequence to tell a move from an insertion or removal.
  if common == old.count, common == new.count { return true }
  let kept = old.count - new.difference(from: old).removals.count
  return kept < common
}

// What changed between two reads, by what the lines say. Apps such as System Settings hand out new elements for
// unchanged ones, which gives them new numbers; such a line is no change, and comes back under `renumbered` with the
// number to use now. Lines in another order are a change, marked `reordered`, also next to added and removed ones.
func changeReport(before: [String], after: [String]) -> JSON {
  if before == after { return ["changed": false, "added": [String](), "removed": [String]()] }
  let beforeSet = Set(before)
  let afterSet = Set(after)
  let beforeContent = content(of: before)
  let afterContent = content(of: after)
  // What the lines that did not stay exactly the same say, counted on each side.
  var beforeLeft: [String: Int] = [:]
  var afterLeft: [String: Int] = [:]
  for (line, text) in zip(before, beforeContent) where !afterSet.contains(line) { beforeLeft[text, default: 0] += 1 }
  for (line, text) in zip(after, afterContent) where !beforeSet.contains(line) { afterLeft[text, default: 0] += 1 }
  var added: [String] = []
  var renumbered: [String] = []
  for (line, text) in zip(after, afterContent) where !beforeSet.contains(line) {
    if takeOccurrence(text, from: &beforeLeft) { renumbered.append(line) }
    else { added.append(line) }
  }
  var removed: [String] = []
  for (line, text) in zip(before, beforeContent) where !afterSet.contains(line) {
    if !takeOccurrence(text, from: &afterLeft) { removed.append(line) }
  }
  let limit = 40
  let trimmed = { (lines: [String]) in lines.prefix(limit).map { $0.trimmingCharacters(in: .whitespaces) } }
  // Lines in another order are a change no added or removed line shows.
  let reordered = numberedLinesMoved(before: before, after: after) || contentMoved(before: beforeContent, after: afterContent)
  var report: JSON = ["changed": !(added.isEmpty && removed.isEmpty) || reordered, "added": trimmed(added), "removed": trimmed(removed)]
  if reordered { report["reordered"] = true }
  if added.count > limit || removed.count > limit { report["more_changes"] = true }
  if !renumbered.isEmpty { report["renumbered"] = trimmed(renumbered) }
  if renumbered.count > limit { report["more_renumbered"] = true }
  return report
}
