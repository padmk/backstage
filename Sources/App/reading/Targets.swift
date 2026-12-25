// Finding a control by what it says, so an agent acts on `Save` or on the field labelled `Name` without reading the
// window first, and waiting for it when it is not there yet. Only a control that says exactly the name is acted on: "Delete"
// is not "Delete All", and a name that fits several controls is never guessed at. The agent gets those as candidates.

import AppKit
import ApplicationServices

private let defaultWaitSeconds = 3.0
private let maxWaitSeconds = 30.0
private let targetPollSeconds = 0.15
// A window cut at the usual limit is searched once more this far before the name counts as missing.
let deepSearchElements = 4000
private let maxListedMatches = 8
// Windows behind the front one that are searched too, once the wait for the front one is over.
let maxOtherWindows = 5
let minOtherWindowsSeconds = 2.0
private let menuBarSeconds = 1.0
private let elsewhereAfterSeconds = 1.0
// Elements whose place on the screen is read to tell which is near; each costs two round trips to the app. When the
// structure of the window leaves more than this many as close, none of them is chosen.
private let maxMeasured = 400

// What an element says and is, as the tree read it.
struct TreeNode {
  let element: AXUIElement
  let depth: Int
  let role: String
  let subrole: String?
  // Its title and description, placeholder and identifier.
  let names: [String]
  // What it holds or shows; nil for a secure field.
  let value: String?
  let enabled: Bool
  let editable: Bool
  let actions: [String]
  // Told apart from the other names, since nobody sees it.
  var identifier: String?

  var texts: [String] { names + [value].compactMap { $0 } }

  // Whether this is its role or subrole, written as in a line (Button), as macOS does (AXButton) or in words (text field).
  func hasRole(_ role: String) -> Bool {
    let wanted = role.lowercased().replacingOccurrences(of: " ", with: "")
    return [self.role, subrole ?? ""].contains { $0.lowercased() == wanted || $0.lowercased() == "ax" + wanted }
  }
}

enum TargetUse {
  // `read` changes nothing, so a part of the name is enough there.
  case press, edit, read, any

  init(tool: String) {
    switch tool {
    case "press": self = .press
    case "set_value", "type_text", "select_text": self = .edit
    case "read_text", "scroll": self = .read
    default: self = .any
    }
  }
}

struct TargetQuery {
  // Empty for whatever has the role.
  let name: String
  let role: String?
  let near: String?

  init?(_ params: JSON, prefix: String = "") {
    let name = params["\(prefix)name"] as? String ?? ""
    let role = (params["\(prefix)role"] as? String).flatMap { plain($0).isEmpty ? nil : $0 }
    guard !plain(name).isEmpty || role != nil else { return nil }
    // One that says nothing is as good as none: everything would be near it.
    let near = (params["\(prefix)near"] as? String).flatMap { plain($0).isEmpty ? nil : $0 }
    self.init(name: name, role: role, near: near)
  }

  init(name: String, role: String? = nil, near: String? = nil) {
    self.name = name
    self.role = role
    self.near = near
  }

  var text: String {
    (name.isEmpty ? "the role" : "\"\(name)\"") + (role.map { " (\($0))" } ?? "") + (near.map { " near \"\($0)\"" } ?? "")
  }
}

enum TargetMatch: Equatable {
  case one(Int)
  case several([Int])
  // Lines that say the name within more, then those that share a word with it.
  case none(closest: [Int])

  var indices: [Int] {
    switch self {
    case .one(let index): [index]
    case .several(let indices): indices
    case .none: []
    }
  }

  var isSeveral: Bool { indices.count > 1 }
}

// Letter case, a trailing colon and three dots for an ellipsis make no difference.
func plain(_ text: String) -> String {
  var text = text.lowercased().replacingOccurrences(of: "...", with: "…").trimmingCharacters(in: .whitespacesAndNewlines)
  while text.hasSuffix(":") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
  return text
}

// "Save As" also names "Save As…".
private func withoutEllipsis(_ text: String) -> String {
  text.hasSuffix("…") ? String(text.dropLast()).trimmingCharacters(in: .whitespaces) : text
}

private func words(of text: String) -> [Substring] { plain(text).split { !$0.isLetter && !$0.isNumber } }

// The same with the signs inside and at the end of a word that tell it from another: C++ is not C, nor a+b@example.com a.b@example.com.
private func signedWords(of text: String) -> [String] {
  plain(text).split { $0.isWhitespace || "/|–—".contains($0) }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?…()[]\"'“”„«»•·-")) }.filter { !$0.isEmpty }
}

// Whether the text has all the words in a row: "Bread" is in "Rye Bread", not in "Breadcrumbs".
private func says(_ text: String, theWords wanted: [String]) -> Bool {
  let own = signedWords(of: text)
  guard !wanted.isEmpty, own.count >= wanted.count else { return false }
  return (0...(own.count - wanted.count)).contains { own[$0..<($0 + wanted.count)].elementsEqual(wanted) }
}

// Whether a label says these two and nothing else, one after the other: "Delete Bread", "Bread, Delete". The signs in them
// count, since C is not C++.
private func says(_ label: String, both name: String, and near: String) -> Bool {
  let quotes = "\"“”„«»"
  func bare(_ text: String) -> String { near.contains(where: quotes.contains) ? plain(text) : plain(text).filter { !quotes.contains($0) } }
  let label = withoutEllipsis(bare(label)), name = bare(name), near = bare(near)
  guard !name.isEmpty, !near.isEmpty, label.count > name.count + near.count else { return false }
  return [(name, near), (near, name)].contains { first, second in
    guard label.hasPrefix(first), label.hasSuffix(second) else { return false }
    let between = label.dropFirst(first.count).dropLast(second.count)
    return between.last?.isWhitespace == true && isSeparator(between)
  }
}

// A space, with a sign that stands after the first part (", ") or alone (" - "). One that touches a part belongs to it, as
// in "C-, Delete".
private func isSeparator(_ text: Substring) -> Bool {
  let sign = text.trimmingCharacters(in: .whitespaces)
  return sign.isEmpty || (sign.count == 1 && (",:;".contains(sign) || (text.first?.isWhitespace == true && "·|–—-".contains(sign))))
}

private let pressRoles: Set<String> = [kAXButtonRole, "AXLink", kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
                                       kAXMenuItemRole, kAXDisclosureTriangleRole]
private let editRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField", kAXPopUpButtonRole, kAXMenuButtonRole, kAXSliderRole,
                                      kAXIncrementorRole, kAXDateFieldRole]
// Controls that press something else than the field beside them, so their title is no label.
private let commandRoles: Set<String> = [kAXButtonRole, "AXLink", kAXMenuButtonRole, kAXMenuItemRole]
private let listRoles: Set<String> = [kAXRowRole, kAXCellRole]
// How far a field may be from the text that names it, in points.
private let maxLabelGapBeside: CGFloat = 400
private let maxLabelGapAfter: CGFloat = 40
private let maxLabelGapAbove: CGFloat = 40
private let frameRoles: Set<String> = [kAXWindowRole, kAXApplicationRole, kAXMenuBarRole]

// Request-local memoization of element geometry within a single TargetFinder instance, including nil misses.
private final class FrameMemo {
  private var cache: [Int: CGRect?] = [:]
  private let lookup: (Int) -> CGRect?

  init(_ lookup: @escaping (Int) -> CGRect?) { self.lookup = lookup }

  func frame(at index: Int) -> CGRect? {
    if let cached = cache[index] { return cached }
    let measured = lookup(index)
    cache[index] = measured
    return measured
  }
}

struct TargetFinder {
  let nodes: [TreeNode]
  // An element's place on the screen; the tests pass their own.
  private let frames: FrameMemo
  private let parents: [Int?]

  init(nodes: [TreeNode], frameOf: ((Int) -> CGRect?)? = nil) {
    self.nodes = nodes
    let lookup = frameOf ?? { frame(of: nodes[$0].element) }
    frames = FrameMemo(lookup)
    parents = parentIndices(depths: nodes.map(\.depth))
  }

  private func frameOf(_ index: Int) -> CGRect? { frames.frame(at: index) }

  // The element and what it is in, from the inside out.
  private func chain(from index: Int) -> some Sequence<Int> { sequence(first: index) { parents[$0] } }

  private func ancestors(_ index: Int) -> some Sequence<Int> { chain(from: index).dropFirst() }

  func find(_ query: TargetQuery, for use: TargetUse, includeClosest: Bool = true) -> TargetMatch {
    let candidates = nodes.indices.filter { index in
      if let role = query.role { return nodes[index].hasRole(role) }
      return !frameRoles.contains(nodes[index].role)
    }
    var found = named(query.name, in: candidates, for: use)
    // A control without a name is asked for by what it is: the role alone, or as the name too.
    if found.isEmpty, let role = query.role, plain(role) == plain(query.name) { found = candidates }
    let within = found.isEmpty ? candidates.filter { nodes[$0].texts.contains { plain($0).contains(plain(query.name)) } } : []
    if found.isEmpty, use == .read { found = within }
    // A field whose label is beside it has no name of its own to fit together with the role.
    if found.isEmpty, use == .edit, query.role != nil, !plain(query.name).isEmpty {
      found = labelled(by: named(query.name, in: nodes.indices.filter { !frameRoles.contains(nodes[$0].role) }, for: use), among: candidates.filter(isField))
    }
    if found.isEmpty, let near = query.near {
      // A control that says the name and `near` itself, and nothing else, is the one meant: Delete near Bread is "Delete Bread".
      found = within.filter { nodes[$0].names.contains { says($0, both: query.name, and: near) } }
      if !found.isEmpty { return result(narrowed(found, query: query, for: use)) }
    }
    guard !found.isEmpty else { return .none(closest: includeClosest ? closest(to: query.name, first: within) : []) }
    found = narrowed(found, query: query, for: use)
    guard !found.isEmpty else { return .none(closest: includeClosest ? closest(to: query.name) : []) }
    if let near = query.near {
      let all = anchors(near), anchors = all.filter { !found.contains($0) }
      // Without anything to be near, none is meant, also when only one has the name: what `near` says may still come.
      found = anchors.isEmpty ? found.filter(all.contains) : nearest(sharingARow(found, with: anchors), to: anchors).filter { !isInAnotherRow($0, than: anchors) }
      guard !found.isEmpty else { return .none(closest: includeClosest ? closest(to: near) : []) }
    }
    return result(found)
  }

  // Whether rows that a list left out may hold a match too, or the only one.
  func mayBeInUnreadRow(_ match: TargetMatch, lists: Set<Int>) -> Bool {
    guard !lists.isEmpty, case .one(let index) = match else { return !lists.isEmpty }
    return ancestors(index).contains(where: lists.contains)
  }

  // Lists of SwiftUI describe rows out of view with texts that do not know what they are in, so the row such a text was
  // read in is what gets pressed.
  func rowIfDetached(_ index: Int, isDetached: (AXUIElement) -> Bool = isWithoutParent) -> Int {
    guard nodes[index].role == kAXStaticTextRole, nodes[index].enabled, nodes[index].actions.isEmpty, let row = row(index), row != index, nodes[row].role == kAXRowRole, isDetached(nodes[index].element) else { return index }
    return row
  }

  private func result(_ found: [Int]) -> TargetMatch { found.count == 1 ? .one(found[0]) : .several(found) }

  private func narrowed(_ found: [Int], query: TargetQuery, for use: TargetUse) -> [Int] {
    guard query.role == nil else { return outermost(found, use: use) }
    switch use {
    case .press: return outermost(pressable(found), use: use)
    case .edit: return outermost(editable(found), use: use)
    case .read:
      // The label of a field says no more than its name, so the field is what is asked about.
      let more = found.filter { index in nodes[index].role != kAXStaticTextRole || names(index, for: use).contains { plain($0) != plain(query.name) && $0 != nodes[index].identifier } }
      if more.contains(where: isField) { return outermost(more, use: use) }
      let fields = more.isEmpty ? labelled(by: found, among: nodes.indices.filter(isField)) : []
      return outermost(fields.isEmpty ? found : fields, use: use)
    case .any: return outermost(found, use: use)
    }
  }

  // What an element is called. What stands in a field is not its name, except in a list, where apps such as Finder show
  // the name of a row in a field; a value is never replaced by naming the old one.
  private func names(_ index: Int, for use: TargetUse) -> [String] {
    let holdsText = isField(index) && nodes[index].role != kAXPopUpButtonRole
    return holdsText && (use == .edit || !isInList(index)) ? nodes[index].names : nodes[index].texts
  }

  private func isInList(_ index: Int) -> Bool { ancestors(index).contains { listRoles.contains(nodes[$0].role) } }

  // The elements that say exactly the name, or else the name and an ellipsis.
  private func named(_ name: String, in candidates: [Int], for use: TargetUse) -> [Int] {
    let wanted = plain(name)
    if wanted.isEmpty { return candidates }
    let exact = candidates.filter { names($0, for: use).contains { plain($0) == wanted } }
    if !exact.isEmpty { return exact }
    return candidates.filter { names($0, for: use).contains { withoutEllipsis(plain($0)) == withoutEllipsis(wanted) } }
  }

  // What `near` names: the elements that say exactly that, or else those that have its words among others.
  private func anchors(_ near: String) -> [Int] {
    let candidates = nodes.indices.filter { !frameRoles.contains(nodes[$0].role) }
    let exact = named(near, in: candidates, for: .any)
    let wanted = signedWords(of: near)
    return exact.isEmpty ? candidates.filter { names($0, for: .any).contains { says($0, theWords: wanted) } } : exact
  }

  // Controls win over text that says the same. A label inside a control stands for the control.
  private func pressable(_ found: [Int]) -> [Int] {
    let controls = found.filter { !nodes[$0].actions.isEmpty || pressRoles.contains(nodes[$0].role) }
    if !controls.isEmpty { return controls }
    return unique(found.map { index in ancestors(index).prefix(3).first { pressRoles.contains(nodes[$0].role) } ?? index })
  }

  // A field is often named only by the text beside or above it. A text with no field that close names none.
  private func editable(_ found: [Int]) -> [Int] {
    let fields = found.filter(isField)
    if !fields.isEmpty { return fields }
    return labelled(by: found, among: nodes.indices.filter(isField))
  }

  private func labelled(by found: [Int], among all: [Int]) -> [Int] {
    unique(found.filter { !commandRoles.contains(nodes[$0].role) }.flatMap { label in
      nearest(all, to: [label]).filter { isLabel(label, of: $0) }
    })
  }

  private func isLabel(_ label: Int, of field: Int) -> Bool {
    // Inside the text, or around it.
    if [label, field].contains(sharedPart(label, field)) { return true }
    guard let place = frameOf(label), let box = frameOf(field) else { return parents[label] == parents[field] }
    if isOnOneLine(place, box) {
      // Another label between them names the field instead.
      let between = nodes.indices[min(label, field)...max(label, field)].dropFirst().dropLast().filter { nodes[$0].role == kAXStaticTextRole }
      guard between.count <= maxMeasured, !between.contains(where: { index in
        frameOf(index).map { isOnOneLine($0, box) && $0.midX > min(place.midX, box.midX) && $0.midX < max(place.midX, box.midX) } ?? false
      }) else { return false }
      return box.midX >= place.midX ? box.minX - place.maxX <= maxLabelGapBeside : place.minX - box.maxX <= maxLabelGapAfter
    }
    return box.minY >= place.midY && box.minY - place.maxY <= maxLabelGapAbove && box.minX < place.maxX && box.maxX > place.minX
  }

  private func isOnOneLine(_ first: CGRect, _ second: CGRect) -> Bool {
    min(first.maxY, second.maxY) - max(first.minY, second.minY) > min(first.height, second.height) / 2
  }

  private func isField(_ index: Int) -> Bool { nodes[index].editable || editRoles.contains(nodes[index].role) }

  // A row, its cell and the text in it often say the same: they are one thing. A press or a value goes to the innermost
  // control, anything else to the outermost element.
  private func outermost(_ found: [Int], use: TargetUse) -> [Int] {
    let set = Set(found)
    if use == .any || use == .read { return found.filter { index in !ancestors(index).contains(where: set.contains) } }
    let holding = Set(found.flatMap { ancestors($0) })
    return found.filter { !holding.contains($0) }
  }

  private func unique(_ list: [Int]) -> [Int] {
    var seen = Set<Int>()
    return list.filter { seen.insert($0).inserted }
  }

  private struct Nearness {
    let index: Int
    let sameRow: Bool
    let distance: CGFloat
  }

  // Without the candidates that sit in another row of a list than every anchor: the Delete button of Milk is not near
  // Bread, also when Bread has none.
  private func sharingARow(_ candidates: [Int], with anchors: [Int]) -> [Int] {
    let rows = Set(anchors.compactMap(row))
    // A heading above a list can name what is in it; what stands in a field, such as a search, names no row.
    let hasHeading = rows.isEmpty && anchors.contains { !isField($0) }
    return candidates.filter { candidate in row(candidate).map { rows.contains($0) || hasHeading } ?? true }
  }

  // The innermost row, or in a list without rows the outermost cell.
  private func row(_ index: Int) -> Int? {
    var cell: Int?
    for index in chain(from: index) {
      if nodes[index].role == kAXRowRole { return index }
      if nodes[index].role == kAXCellRole { cell = index }
    }
    return cell
  }

  // The same in a list that has neither, as on many web pages: the candidate stands beside a text like the anchor, lined up
  // with it, so it belongs to that one. In a list of groups, that text is anywhere in the candidate's group.
  private func isInAnotherRow(_ candidate: Int, than anchors: [Int]) -> Bool {
    guard row(candidate) == nil, let box = frameOf(candidate) else { return false }
    return anchors.allSatisfy { anchor in
      let part = sharedPart(candidate, anchor)
      guard part != candidate, part != anchor, let place = frameOf(anchor), !isOnOneLine(place, box) else { return false }
      let own = branch(of: candidate, below: part), other = branch(of: anchor, below: part)
      let isGroup = own != candidate && nodes[own].role == nodes[other].role
      // By what they are first, since each place is asked of the app; the closest ones come first.
      let peers = nodes.indices.filter { peer in
        nodes[peer].role == nodes[anchor].role && peer != candidate && !anchors.contains(peer) && nodes[peer].texts.contains { !$0.isEmpty }
          && (isGroup ? branch(of: peer, below: part) == own : parents[peer] == parents[candidate])
      }
      return peers.sorted { abs($0 - candidate) < abs($1 - candidate) }.prefix(maxMeasured).contains { peer in
        guard let line = frameOf(peer) else { return false }
        return abs(line.minX - place.minX) <= 2 && abs(line.height - place.height) <= 1 && (isGroup || isOnOneLine(line, box))
      }
    }
  }

  // The element itself or the one around it that lies directly in `part`.
  private func branch(of index: Int, below part: Int?) -> Int {
    var index = index
    while let parent = parents[index], parent != part { index = parent }
    return index
  }

  // The candidates closest to an anchor: first those that share the most enclosing parts with it (its row, its group),
  // then those on its line, then by distance, where what comes before the anchor counts as twice as far, since a label
  // names what follows it. An anchor over what another one is in, such as a heading that says the same, says less than
  // that one. Anchors that point at different candidates leave them all, since any may be the one meant.
  private func nearest(_ candidates: [Int], to anchors: [Int]) -> [Int] {
    guard candidates.count * anchors.count <= 20_000 else { return candidates }
    guard !candidates.isEmpty else { return [] }
    let all = anchors.map { anchor -> Pull in
      let parts = candidates.map { sharedPart($0, anchor) }
      let deepest = parts.max { depth($0) < depth($1) } ?? nil
      return Pull(anchor: anchor, part: deepest, tied: candidates.indices.filter { depth(parts[$0]) == depth(deepest) }.map { candidates[$0] })
    }
    var around = Set<Int?>()
    for part in Set(all.map(\.part)) {
      var current = part
      while let index = current {
        current = parents[index]
        around.insert(current)
      }
    }
    let pulls = all.compactMap { pull -> Pull? in
      guard around.contains(pull.part) else { return pull }
      // One with a control on its own line is a row too, only not as deep as another.
      guard pull.tied.count <= maxMeasured, let place = frameOf(pull.anchor) else { return nil }
      let beside = pull.tied.filter { frameOf($0).map { isOnOneLine(place, $0) } == true }
      return beside.isEmpty ? nil : Pull(anchor: pull.anchor, part: pull.part, tied: beside)
    }
    // Only what the structure leaves tied is measured.
    let measured = Set(pulls.flatMap(\.tied))
    if measured.count == 1 { return Array(measured) }
    guard measured.count + pulls.count <= maxMeasured else { return measured.sorted() }
    let boxes = Dictionary(uniqueKeysWithValues: measured.map { ($0, frameOf($0)) })
    // Each row decides for itself, however deep it lies.
    let chosen = Dictionary(grouping: pulls, by: \.part).values.flatMap { pulls -> [Int] in
      let closest = pulls.compactMap { pull -> [Nearness]? in
        let place = frameOf(pull.anchor)
        let pairs = pull.tied.map { nearness(of: $0, box: boxes[$0] ?? nil, to: place) }
        let level = pairs.contains { $0.sameRow } ? pairs.filter(\.sameRow) : pairs
        // A point apart is as close.
        return level.map(\.distance).min().map { least in level.filter { $0.distance <= least + 1 } }
      }
      let onALine = closest.filter { $0[0].sameRow }
      return (onALine.isEmpty ? closest : onALine).joined().map(\.index)
    }
    return Set(chosen).sorted()
  }

  // The candidates that share the innermost part with an anchor.
  private struct Pull {
    let anchor: Int
    let part: Int?
    let tied: [Int]
  }

  private func depth(_ part: Int?) -> Int { part.map { nodes[$0].depth } ?? -1 }

  private func nearness(of index: Int, box: CGRect?, to place: CGRect?) -> Nearness {
    guard let place, let box else { return Nearness(index: index, sameRow: false, distance: .greatestFiniteMagnitude) }
    let sameRow = isOnOneLine(place, box)
    let across = max(0, max(box.minX - place.maxX, place.minX - box.maxX))
    let down = max(0, max(box.minY - place.maxY, place.minY - box.maxY))
    let distance = hypot(across, down)
    let isBefore = sameRow ? box.midX < place.midX : box.midY < place.midY
    return Nearness(index: index, sameRow: sameRow, distance: isBefore ? distance * 2 + 2 : distance)
  }

  // The innermost element that holds both, which can be one of them.
  private func sharedPart(_ first: Int, _ second: Int) -> Int? {
    let around = Set(chain(from: first))
    return chain(from: second).first(where: around.contains)
  }

  private func closest(to name: String, first: [Int] = []) -> [Int] {
    let wanted = Set(words(of: name).filter { $0.count > 2 })
    let scored = wanted.isEmpty ? [] : nodes.indices.map { index in (index, wanted.intersection(nodes[index].texts.flatMap(words)).count) }
    return Array(unique(first + scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)).prefix(5))
  }
}

// Where a named target is: an element, or for a view that shows no elements the text recognized in its picture.
enum FoundTarget {
  case element(number: Int, line: String)
  case text(RecognizedLine, window: PicturedWindow)
}

// The window a picture was taken of, and its size then: a point in the picture means the same place only while both hold.
struct PicturedWindow {
  let element: AXUIElement
  let size: CGSize

  func requireUnchanged() throws {
    guard frame(of: element)?.size == size else {
      throw HelperError(code: "stale_element", message: "The window closed or changed its size since its picture was read, so nothing was done. Try again.")
    }
  }
}

struct TargetSearch {
  let found: FoundTarget
  // The read that found it, which also serves as the state before the action.
  let baseline: LastRead?
  // The title of the window it is in, when that is not the one in front.
  var otherWindow: String?
}

// Looks for the control until it is there and enabled, for `timeout` seconds at most. Called under the app's lock.
func findTarget(_ query: TargetQuery, tool: String, app: AppIdentity, params: JSON, session: AgentSession) throws -> TargetSearch {
  let seconds = min(max((params["timeout"] as? NSNumber)?.doubleValue ?? defaultWaitSeconds, 0), maxWaitSeconds)
  let started = Date(), deadline = started.addingTimeInterval(seconds)
  let scope = params.filter { ["window", "root", "menu_bar", "menu_extras"].contains($0.key) }
  let use = TargetUse(tool: tool)
  // Numbers from here on were given out by these looks; only those shown to the agent stay.
  let mintedFrom = session.table.nextFreeNumber
  var shown = Set<Int>()
  defer { session.table.forget(numbersFrom: mintedFrom, pid: app.pid, keeping: shown) }
  func show(_ indices: [Int], of tree: RenderedTree) -> [String] {
    indices.map { index in
      let line = tree.lines[index].trimmingCharacters(in: .whitespaces)
      if let number = number(ofLine: tree.lines[index]) {
        shown.insert(number)
        if let fingerprint = tree.fingerprints[number] { session.table.acknowledge([number: fingerprint]) }
        session.table.markFound(number)
      }
      return line
    }
  }
  var watch: ChangeWatch?
  var triedText = false
  var triedElsewhere = false
  var triedPartial = false
  var wentDeep = false
  func pause() {
    if watch == nil { watch = ChangeWatch(app: app) }
    let next = min(Date().addingTimeInterval(targetPollSeconds), deadline)
    if let watch { watch.wait(until: next) } else { sleep(seconds: max(0, next.timeIntervalSinceNow)) }
  }
  // The user may exclude the app during the search, and the errors below quote what its windows say.
  func requireAccess() throws {
    try currentConnection()?.throwIfStopped()
    try AccessGate.require(app, session: session)
    try requireSameProcess(app)
  }
  // What the windows do not have may be a command of the app's own item in the menu bar, the only place some apps have.
  func menuBarItem() throws -> TargetSearch? {
    guard use == .press || MenuBarItems.showsInMenuBar(app.pid), scope.isEmpty else { return nil }
    // try?: most apps have no such item.
    guard let read = try? readTree(app: app, params: ["menu_extras": true], session: session, shownToAgent: false, seconds: menuBarSeconds, includeHeader: false),
          read.tree.partialReason == nil, case .one(let index) = TargetFinder(nodes: read.tree.nodes).find(query, for: use), read.tree.nodes[index].enabled
    else { return nil }
    try requireAccess()
    let line = show([index], of: read.tree)[0]
    return number(ofLine: line).map { TargetSearch(found: .element(number: $0, line: "\(line) in the menu bar"), baseline: nil) }
  }
  // Whether another window has it outside its lists, asked once and again at the end, where the answer is also the result.
  var wasElsewhere = false
  var lastSearch: OtherWindows?
  func isElsewhere() throws -> Bool {
    let isLast = Date() >= deadline
    guard isLast || !wasElsewhere else { return true }
    let others = try findInOtherWindows(query, for: use, app: app, session: session, until: deadline, rowsToo: false)
    wasElsewhere = others.outside == 1
    if isLast, wasElsewhere { lastSearch = others }
    return wasElsewhere
  }
  // Each such look takes a picture and reads it.
  while true {
    try requireAccess()
    // What the agent has just opened there lies over the windows, which an app may not tell while it shows a menu.
    if MenuBarItems.showsInMenuBar(app.pid), let item = try menuBarItem() { return item }
    // Whether what this look found lies in another window while some of the app's windows went unread, or in a row of one while
    // the front window has rows that were not read.
    var otherwiseIncomplete = false
    var read: WindowRead
    do {
      read = try readTree(app: app, params: scope, session: session, shownToAgent: false, includeHeader: false)
    } catch let error as HelperError where error.code == "window_not_found" {
      // A screen that locked meanwhile takes every window away.
      try requireScreenUnlocked(tool, params: params, app: app, session: session, byPicture: false)
      if let item = try menuBarItem() { return item }
      guard Date() < deadline else { throw error }
      // The step before may be opening it.
      pause()
      continue
    }
    let finder = TargetFinder(nodes: read.tree.nodes)
    var computedClosest = Date() >= deadline
    var match = finder.find(query, for: use, includeClosest: computedClosest)
    var baseline = LastRead(request: scope, root: read.root, lines: read.tree.lines, isPartial: read.tree.partialReason != nil, cutAtLimit: read.tree.cutAtLimit)
    // One match in the first part of a window says nothing about the rest of it, and one in a row nothing about the rows out
    // of view. A control outside a list is the one meant, whatever the rows say.
    // Such a read takes long, so while nothing has the name yet it is made at first and at the end, and not at all when another
    // window has it outside its lists.
    var activeFinder = finder
    if !match.isSeveral, !wentDeep || !match.indices.isEmpty || Date() >= deadline, read.tree.cutAtLimit || finder.mayBeInUnreadRow(match, lists: read.tree.shortLists),
       try read.tree.cutAtLimit || !scope.isEmpty || !match.indices.isEmpty || !isElsewhere() {
      wentDeep = true
      var wide = scope
      wide["max_elements"] = deepSearchElements
      read = try readTree(app: app, params: wide, session: session, shownToAgent: false, includeHeader: false, allRows: true)
      activeFinder = TargetFinder(nodes: read.tree.nodes)
      computedClosest = Date() >= deadline
      match = activeFinder.find(query, for: use, includeClosest: computedClosest)
    }
    let late = Date() >= deadline
    var otherWindow: String?
    // What the front window is about to show must not be taken from another one that says the same.
    if case .none = match, scope.isEmpty, late {
      let search = try lastSearch ?? findInOtherWindows(query, for: use, app: app, session: session, until: deadline)
      let (others, complete) = (search.found, search.complete)
      otherwiseIncomplete = !complete || read.tree.partialReason != nil || search.outside == 0 && !read.tree.shortLists.isEmpty
      try requireAccess()
      if others.count > 1 {
        let lines = others.flatMap { other in show(Array(other.match.indices.prefix(maxListedMatches)), of: other.read.tree) }
        throw HelperError(code: "ambiguous", message: "Several windows have \(query.text). Give window, or element with one of these numbers:\n" + lines.joined(separator: "\n"))
      }
      if let other = others.first {
        (read, match, otherWindow) = (other.read, other.match, other.title)
        baseline = LastRead(request: ["window": other.window], root: read.root, lines: read.tree.lines, isPartial: read.tree.partialReason != nil, cutAtLimit: read.tree.cutAtLimit)
      }
    }
    try requireAccess()
    switch match {
    case .one(let match):
      let index = use == .press ? TargetFinder(nodes: read.tree.nodes).rowIfDetached(match) : match
      if let reason = read.tree.partialReason ?? (otherwiseIncomplete ? "not every window of the app could be searched" : nil) {
        // An app that answered in part may do better a moment later; a window too large to search in full will not.
        if !read.tree.cutAtLimit, !triedPartial, !late {
          triedPartial = true
          break
        }
        throw HelperError(code: "ambiguous", message: "This fits \(query.text), but not everything was read (\(reason)), so another may too. Give this element's number if it is the one, or root to search in a part:\n" + show([index], of: read.tree)[0])
      }
      if read.tree.nodes[index].enabled || use == .any || late {
        guard read.tree.nodes[index].enabled || use == .any else {
          throw HelperError(code: "disabled", message: "\(show([index], of: read.tree)[0]) is disabled\(seconds > 0 ? ", also after waiting \(shortSeconds(seconds)) s" : "").")
        }
        let line = show([index], of: read.tree)[0]
        guard let number = number(ofLine: line) else { throw HelperError(code: "action_failed", message: "The element has no number: \(usedUpNumbers).") }
        // A row says little itself, so what named it is told too.
        let named = index == match ? line : "\(line) with \(read.tree.lines[match].trimmingCharacters(in: .whitespaces).drop { $0.isNumber }.trimmingCharacters(in: .whitespaces))"
        return TargetSearch(found: .element(number: number, line: named), baseline: baseline, otherWindow: otherWindow)
      }
    case .several(let indices):
      let lines = show(Array(indices.prefix(maxListedMatches)), of: read.tree)
      throw HelperError(code: "ambiguous", message: "\(indices.count) elements fit \(query.text). Give element with one of these numbers, or add role or near:\n" + lines.joined(separator: "\n"))
    case .none(let closest):
      // A control that is about to come has mostly come by then; one in the menu bar, or only drawn, never will.
      let isDue = late || !triedElsewhere && Date().timeIntervalSince(started) >= elsewhereAfterSeconds
      if isDue, let item = try menuBarItem() { return item }
      // A view that shows almost no elements is looked at as a picture at once.
      if use != .edit, !query.name.isEmpty, isDue || !triedText && isOpaque(read.tree), let hit = try recognizedTarget(query, app: app, params: params) {
        return TargetSearch(found: .text(hit.line, window: hit.window), baseline: baseline)
      }
      triedText = true
      triedElsewhere = triedElsewhere || isDue
      if late {
        let suggestions: [Int]
        if computedClosest {
          suggestions = closest
        } else if case .none(let foundClosest) = activeFinder.find(query, for: use, includeClosest: true) {
          suggestions = foundClosest
        } else {
          suggestions = closest
        }
        let near = show(suggestions, of: read.tree)
        var message = "Nothing in \(app.name) says just \(query.text)\(seconds > 0 ? " after waiting \(shortSeconds(seconds)) s" : "")."
        message += near.isEmpty ? " Read the window with get_window_state, or look at a screenshot." : " Give the element's number if one of these is meant:\n" + near.joined(separator: "\n")
        if read.mayBeOld { message += "\n" + oldTreeNote }
        // Qt, and many lists on web pages, have only the rows in view.
        if use != .edit, !near.isEmpty { message += "\nIf it is further down a list, scroll there first." }
        throw HelperError(code: "not_found", message: message)
      }
    }
    pause()
  }
}

// Or already replaced by another one, as SwiftUI does with such texts at every read. One that does not answer now may well
// be in something.
func isWithoutParent(_ element: AXUIElement) -> Bool {
  switch readAttribute(element, kAXParentAttribute) {
  case .absent, .unreadable(.invalidUIElement): true
  default: false
  }
}

func shortSeconds(_ seconds: Double) -> String {
  seconds == seconds.rounded() ? String(Int(seconds)) : String(format: "%.1f", seconds)
}

func isOpaque(_ tree: RenderedTree) -> Bool {
  tree.partialReason == nil && tree.lines.count <= 15 && !tree.nodes.contains { $0.role == "AXWebArea" }
}

// The one place the picture of the window says the name. Recognition can misread, so only a whole line counts, and two
// of them are no answer. What a picture says that may be old is no place to click.
private func recognizedTarget(_ query: TargetQuery, app: AppIdentity, params: JSON) throws -> (line: RecognizedLine, window: PicturedWindow)? {
  guard query.role == nil, query.near == nil, params["action"] == nil, params["root"] == nil, params["menu_bar"] == nil, params["menu_extras"] == nil,
        permissionState(.screenRecording) == .granted else { return nil }
  let window = try selectWindow(try applicationElement(app), params: params)
  guard let size = frame(of: window)?.size else { return nil }
  // A picture that cannot be taken or read leaves the name not found.
  guard let picture = try? captureImage(app: app, window: window), !picture.mayBeOld, let lines = try? recognizedLines(in: picture.image) else { return nil }
  let matches = lines.filter { plain($0.text) == plain(query.name) && $0.confidence >= 0.5 }
  return matches.count == 1 ? (matches[0], PicturedWindow(element: window, size: size)) : nil
}
