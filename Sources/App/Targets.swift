// Finding a control by what it says, so an agent acts on `Save` or on the field labelled `Name` without reading the
// window first, and waiting for it when it is not there yet. Only a control that says exactly the name is acted on: "Delete"
// is not "Delete All", and a name that fits several controls is never guessed at. The agent gets those as candidates.

import AppKit
import ApplicationServices

private let defaultWaitSeconds = 3.0
private let maxWaitSeconds = 30.0
private let targetPollSeconds = 0.15
// A window cut at the usual limit is searched once more this far before the name counts as missing.
private let deepSearchElements = 4000
private let maxListedMatches = 8
// Windows behind the front one that are searched too, once the wait for the front one is over.
private let maxOtherWindows = 5
private let minOtherWindowsSeconds = 2.0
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

  var texts: [String] { names + [value].compactMap { $0 } }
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

// Whether the text has all the words in a row: "Bread" is in "Rye Bread", not in "Breadcrumbs".
private func says(_ text: String, theWords wanted: [Substring]) -> Bool {
  let own = words(of: text)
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
private let editRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField", kAXPopUpButtonRole, kAXSliderRole,
                                      kAXIncrementorRole, kAXDateFieldRole]
// Controls that press something else than the field beside them, so their title is no label.
private let commandRoles: Set<String> = [kAXButtonRole, "AXLink", kAXMenuButtonRole, kAXMenuItemRole]
private let listRoles: Set<String> = [kAXRowRole, kAXCellRole]
// How far a field may be from the text that names it, in points.
private let maxLabelGapBeside: CGFloat = 400
private let maxLabelGapAfter: CGFloat = 40
private let maxLabelGapAbove: CGFloat = 40
private let frameRoles: Set<String> = [kAXWindowRole, kAXApplicationRole, kAXMenuBarRole]

struct TargetFinder {
  let nodes: [TreeNode]
  // An element's place on the screen; the tests pass their own.
  var frameOf: (Int) -> CGRect?
  private let parents: [Int?]

  init(nodes: [TreeNode], frameOf: ((Int) -> CGRect?)? = nil) {
    self.nodes = nodes
    self.frameOf = frameOf ?? { frame(of: nodes[$0].element) }
    var stack: [Int] = []
    parents = nodes.indices.map { index in
      while let top = stack.last, nodes[top].depth >= nodes[index].depth { stack.removeLast() }
      defer { stack.append(index) }
      return stack.last
    }
  }

  func find(_ query: TargetQuery, for use: TargetUse) -> TargetMatch {
    let candidates = nodes.indices.filter { index in
      if let role = query.role { return hasRole(index, role) }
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
    guard !found.isEmpty else { return .none(closest: closest(to: query.name, first: within)) }
    found = narrowed(found, query: query, for: use)
    guard !found.isEmpty else { return .none(closest: closest(to: query.name)) }
    if let near = query.near {
      let all = anchors(near), anchors = all.filter { !found.contains($0) }
      // Without anything to be near, none is meant, also when only one has the name: what `near` says may still come.
      found = anchors.isEmpty ? found.filter(all.contains) : nearest(sharingARow(found, with: anchors), to: anchors).filter { !isInAnotherRow($0, than: anchors) }
      guard !found.isEmpty else { return .none(closest: closest(to: near)) }
    }
    return result(found)
  }

  private func result(_ found: [Int]) -> TargetMatch { found.count == 1 ? .one(found[0]) : .several(found) }

  private func narrowed(_ found: [Int], query: TargetQuery, for use: TargetUse) -> [Int] {
    guard query.role == nil else { return outermost(found, use: use) }
    switch use {
    case .press: return outermost(pressable(found), use: use)
    case .edit: return outermost(editable(found), use: use)
    case .read, .any: return outermost(found, use: use)
    }
  }

  private func hasRole(_ index: Int, _ role: String) -> Bool {
    let wanted = role.lowercased().replacingOccurrences(of: " ", with: "")
    return [nodes[index].role, nodes[index].subrole ?? ""].contains { $0.lowercased() == wanted || $0.lowercased() == "ax" + wanted }
  }

  // What an element is called. What stands in a field is not its name, except in a list, where apps such as Finder show
  // the name of a row in a field; a value is never replaced by naming the old one.
  private func names(_ index: Int, for use: TargetUse) -> [String] {
    let holdsText = isField(index) && nodes[index].role != kAXPopUpButtonRole
    return holdsText && (use == .edit || !isInList(index)) ? nodes[index].names : nodes[index].texts
  }

  private func isInList(_ index: Int) -> Bool {
    var current = parents[index]
    while let index = current {
      if listRoles.contains(nodes[index].role) { return true }
      current = parents[index]
    }
    return false
  }

  // The elements that say exactly the name, or else the name and an ellipsis.
  private func named(_ name: String, in candidates: [Int], for use: TargetUse) -> [Int] {
    let wanted = plain(name)
    if wanted.isEmpty { return candidates }
    let exact = candidates.filter { names($0, for: use).contains { plain($0) == wanted } }
    return exact.isEmpty ? candidates.filter { names($0, for: use).contains { withoutEllipsis(plain($0)) == withoutEllipsis(wanted) } } : exact
  }

  // What `near` names: the elements that say exactly that, or else those that have its words among others.
  private func anchors(_ near: String) -> [Int] {
    let candidates = nodes.indices.filter { !frameRoles.contains(nodes[$0].role) }
    let exact = named(near, in: candidates, for: .any)
    let wanted = words(of: near)
    return exact.isEmpty ? candidates.filter { names($0, for: .any).contains { says($0, theWords: wanted) } } : exact
  }

  // Controls win over text that says the same. A label inside a control stands for the control.
  private func pressable(_ found: [Int]) -> [Int] {
    let controls = found.filter { !nodes[$0].actions.isEmpty || pressRoles.contains(nodes[$0].role) }
    if !controls.isEmpty { return controls }
    return unique(found.map { index in
      var current = parents[index]
      for _ in 0..<3 {
        guard let parent = current else { break }
        if pressRoles.contains(nodes[parent].role) { return parent }
        current = parents[parent]
      }
      return index
    })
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
    if isOnOneLine(place, box) { return box.midX >= place.midX ? box.minX - place.maxX <= maxLabelGapBeside : place.minX - box.maxX <= maxLabelGapAfter }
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
    func ancestors(_ index: Int) -> [Int] {
      var list: [Int] = []
      var current = parents[index]
      while let parent = current {
        list.append(parent)
        current = parents[parent]
      }
      return list
    }
    if use == .any || use == .read { return found.filter { index in !ancestors(index).contains(where: set.contains) } }
    let holding = Set(found.flatMap(ancestors))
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
    var current: Int? = index
    var cell: Int?
    while let index = current {
      if nodes[index].role == kAXRowRole { return index }
      if nodes[index].role == kAXCellRole { cell = index }
      current = parents[index]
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
    return Nearness(index: index, sameRow: sameRow, distance: isBefore ? distance * 2 + 1 : distance)
  }

  // The innermost element that holds both, which can be one of them.
  private func sharedPart(_ first: Int, _ second: Int) -> Int? {
    var chain = Set<Int>()
    var current: Int? = first
    while let index = current {
      chain.insert(index)
      current = parents[index]
    }
    current = second
    while let index = current {
      if chain.contains(index) { return index }
      current = parents[index]
    }
    return nil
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
  let deadline = Date().addingTimeInterval(seconds)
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
  var triedPartial = false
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
  while true {
    try requireAccess()
    // Whether what this look found lies in another window while some of the app's windows went unread.
    var otherwiseIncomplete = false
    var read: WindowRead
    do {
      read = try readTree(app: app, params: scope, session: session, shownToAgent: false, includeHeader: false)
    } catch let error as HelperError where error.code == "window_not_found" {
      // A screen that locked meanwhile takes every window away.
      try requireScreenUnlocked(tool, params: params, app: app, session: session, byPicture: false)
      guard Date() < deadline else { throw error }
      // The step before may be opening it.
      pause()
      continue
    }
    var match = TargetFinder(nodes: read.tree.nodes).find(query, for: use)
    var baseline = LastRead(request: scope, root: read.root, lines: read.tree.lines, isPartial: read.tree.partialReason != nil, cutAtLimit: read.tree.cutAtLimit)
    // One match in the first part of a window says nothing about the rest of it.
    if read.tree.cutAtLimit, !match.isSeveral {
      var wide = scope
      wide["max_elements"] = deepSearchElements
      read = try readTree(app: app, params: wide, session: session, shownToAgent: false, includeHeader: false)
      match = TargetFinder(nodes: read.tree.nodes).find(query, for: use)
    }
    let late = Date() >= deadline
    var otherWindow: String?
    // What the front window is about to show must not be taken from another one that says the same.
    if case .none = match, scope.isEmpty, late {
      let (others, complete) = try findInOtherWindows(query, for: use, app: app, session: session, until: deadline)
      otherwiseIncomplete = !complete || read.tree.partialReason != nil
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
    case .one(let index):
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
        return TargetSearch(found: .element(number: number, line: line), baseline: baseline, otherWindow: otherWindow)
      }
    case .several(let indices):
      let lines = show(Array(indices.prefix(maxListedMatches)), of: read.tree)
      throw HelperError(code: "ambiguous", message: "\(indices.count) elements fit \(query.text). Give element with one of these numbers, or add role or near:\n" + lines.joined(separator: "\n"))
    case .none(let closest):
      // A view that shows almost no elements is looked at as a picture at once, any other only when the wait is over.
      if use != .edit, !query.name.isEmpty, !triedText || late, late || isOpaque(read.tree), let hit = try recognizedTarget(query, app: app, params: params) {
        return TargetSearch(found: .text(hit.line, window: hit.window), baseline: baseline)
      }
      triedText = true
      if late {
        let near = show(closest, of: read.tree)
        var message = "Nothing in \(app.name) says just \(query.text)\(seconds > 0 ? " after waiting \(shortSeconds(seconds)) s" : "")."
        message += near.isEmpty ? " Read the window with get_window_state, or look at a screenshot." : " Give the element's number if one of these is meant:\n" + near.joined(separator: "\n")
        throw HelperError(code: "not_found", message: message)
      }
    }
    pause()
  }
}

private struct OtherWindow {
  let window: Int
  let title: String
  let read: WindowRead
  let match: TargetMatch
}

// What the front window does not have may be in other ones of the app. `complete` tells whether all of them were read in
// full; the search ends once two have it.
private func findInOtherWindows(_ query: TargetQuery, for use: TargetUse, app: AppIdentity, session: AgentSession, until deadline: Date) throws
  -> (found: [OtherWindow], complete: Bool) {
  let count = windows(of: AXUIElementCreateApplication(app.pid)).count
  let end = max(deadline, Date().addingTimeInterval(minOtherWindowsSeconds))
  var found: [OtherWindow] = []
  var complete = count <= maxOtherWindows + 1
  for index in 1..<max(1, min(count, maxOtherWindows + 1)) where found.count < 2 {
    try currentConnection()?.throwIfStopped()
    let left = end.timeIntervalSinceNow
    // try?: a window that closed meanwhile, or does not answer, leaves the search incomplete.
    guard left > 0, let read = try? readTree(app: app, params: ["window": index, "max_elements": deepSearchElements], session: session,
                                             shownToAgent: false, seconds: left, includeHeader: false) else {
      complete = false
      continue
    }
    if read.tree.partialReason != nil { complete = false }
    let match = TargetFinder(nodes: read.tree.nodes).find(query, for: use)
    if !match.indices.isEmpty { found.append(OtherWindow(window: index, title: read.root.flatMap { stringAttribute($0, kAXTitleAttribute) } ?? "", read: read, match: match)) }
  }
  return (found, complete)
}

func shortSeconds(_ seconds: Double) -> String {
  seconds == seconds.rounded() ? String(Int(seconds)) : String(format: "%.1f", seconds)
}

func isOpaque(_ tree: RenderedTree) -> Bool {
  tree.partialReason == nil && tree.lines.count <= 15 && !tree.nodes.contains { $0.role == "AXWebArea" }
}

// The one place the picture of the window says the name. Recognition can misread, so only a whole line counts, and two
// of them are no answer.
private func recognizedTarget(_ query: TargetQuery, app: AppIdentity, params: JSON) throws -> (line: RecognizedLine, window: PicturedWindow)? {
  guard query.role == nil, query.near == nil, params["action"] == nil, params["root"] == nil, params["menu_bar"] == nil, params["menu_extras"] == nil,
        permissionState(.screenRecording) == .granted else { return nil }
  let window = try selectWindow(try applicationElement(app), params: params)
  guard let size = frame(of: window)?.size else { return nil }
  // A picture that cannot be taken or read leaves the name not found.
  guard let image = try? captureImage(pid: app.pid, window: window).image, let lines = try? recognizedLines(in: image) else { return nil }
  let matches = lines.filter { plain($0.text) == plain(query.name) && $0.confidence >= 0.5 }
  return matches.count == 1 ? (matches[0], PicturedWindow(element: window, size: size)) : nil
}
