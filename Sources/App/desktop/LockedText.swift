// Working in windows by what they say while the screen is locked. macOS gives out no elements then, so the text is read
// from the window's picture: a window can be read, a control found by its words, and the effect of an action seen by
// comparing the pictures from before and after it.

import AppKit
import Foundation

private let maxWindows = 5
private let maxShownLines = 200
private let maxNewWindowLines = 60
private let maxChangedLines = 40
private let defaultFindSeconds = 3.0
private let maxFindSeconds = 30.0
private let lookAgainSeconds = 0.3
// An app that shows nothing new this long after an action is taken as unchanged; one that keeps changing is reported
// as it is after `settleSeconds`.
private let effectSeconds = 1.0
private let settleSeconds = 3.0
private let frameGapSeconds = 0.15

extension RecognizedLine {
  var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
  // What the agent reads: the text and the point to click.
  var shown: String { "\"\(clamped(text))\" \(wholePoints(center.x)),\(wholePoints(center.y))" }
}

func lockedHeader(app: AppIdentity) -> String {
  let titles = lockedWindows(pid: app.pid).enumerated().map { "\($0.offset):\"\(clamped($0.element.title))\"" }
  return "app=\"\(app.name)\" windows=[\(titles.joined(separator: " "))] screen=locked"
}

// MARK: Reading

func lockedWindowState(app: AppIdentity, params: JSON) throws -> JSON {
  let window = try lockedWindow(app: app, params: params)
  let image = try lockedImage(of: window)
  let lines = try recognizedLines(in: image)
  var text = [lockedHeader(app: app)]
  let query = plain(params["query"] as? String ?? "")
  let found = query.isEmpty ? lines : lines.filter { plain($0.text).contains(query) }
  text.append(found.isEmpty ? (query.isEmpty ? "The picture of \"\(clamped(window.title))\" shows no text." : "Nothing in the picture says \"\(query)\".")
    : "Text in the picture of \"\(clamped(window.title))\", each with its point x,y:")
  text += found.prefix(maxShownLines).map(\.shown)
  if found.count > maxShownLines { text.append("[\(found.count - maxShownLines) more]") }
  text.append("[The screen is locked, so there are no element numbers. Act by name, or with click_at and a point.]")
  var reply: JSON = ["tree": text.joined(separator: "\n")]
  if params["screenshot"] as? Bool == true { reply.merge(try pictureReply(image, title: window.title)) { current, _ in current } }
  return reply
}

// The line that holds the text, in the window asked for or in any of the first ones, whose title comes with it when it is
// not the front one. What is to go away is looked for in the front one alone, as on an unlocked screen. `counts` decides for one
// behind it, from its number and whether it says the text.
func lockedLine(containing text: String, app: AppIdentity, params: JSON, onlyFront: Bool, counts: (CGWindowID, Bool) -> Bool) throws -> (line: RecognizedLine, otherWindow: String?)? {
  for (index, window) in try searchedWindows(app: app, params: params).prefix(onlyFront ? 1 : maxWindows).enumerated() {
    let line = try recognizedLines(in: lockedImage(of: window)).first { plain($0.text).contains(plain(text)) }
    if index == 0 ? line != nil : counts(window.number, line != nil), let line { return (line, index == 0 ? nil : window.title) }
  }
  return nil
}

// The window asked for, or the front one and then those behind it.
private func searchedWindows(app: AppIdentity, params: JSON) throws -> [LockedWindow] {
  params["window"] == nil ? Array(lockedWindows(pid: app.pid).prefix(maxWindows)) : [try lockedWindow(app: app, params: params)]
}

// MARK: Finding

enum LockedMatch: Equatable {
  case one(RecognizedLine)
  case several([RecognizedLine])
  case none(closest: [RecognizedLine])
}

// A line counts only when it says the name and nothing else: "Save" is not "Don't Save".
func lockedMatch(_ name: String, near: String?, in lines: [RecognizedLine]) -> LockedMatch {
  let sure = lines.filter { $0.confidence >= 0.5 }
  let found = sure.filter { plain($0.text) == plain(name) }
  guard !found.isEmpty else { return .none(closest: closest(to: name, in: lines)) }
  guard let near else { return found.count == 1 ? .one(found[0]) : .several(found) }
  let anchors = sure.filter { plain($0.text) == plain(near) }
  guard !anchors.isEmpty else { return .none(closest: closest(to: near, in: lines)) }
  // What stands in the same row belongs together, however wide the window. In another row it belongs to something else:
  // the only Delete button left is not that of a line without one.
  let chosen = anchors.flatMap { anchor -> [RecognizedLine] in
    func distance(_ line: RecognizedLine) -> CGFloat { abs(anchor.center.x - line.center.x) }
    let row = found.filter { abs(anchor.center.y - $0.center.y) < max(anchor.frame.height, $0.frame.height) / 2 }
    guard let best = row.map(distance).min() else { return [] }
    return row.filter { distance($0) - best < 2 }
  }
  let unique = found.filter(chosen.contains)
  return unique.isEmpty ? .none(closest: found) : unique.count == 1 ? .one(unique[0]) : .several(unique)
}

private func closest(to name: String, in lines: [RecognizedLine]) -> [RecognizedLine] {
  func words(_ text: String) -> Set<Substring> { Set(plain(text).split { !$0.isLetter && !$0.isNumber }) }
  let wanted = words(name)
  return Array(lines.filter { !wanted.isDisjoint(with: words($0.text)) }.prefix(5))
}

struct LockedPlace {
  let window: LockedWindow
  // From the window's top left corner.
  let point: CGPoint
  var matched: String?

  var target: PointerTarget { window.target }
  var onScreen: CGPoint { CGPoint(x: window.bounds.minX + point.x, y: window.bounds.minY + point.y) }

  func isUnchanged(app: AppIdentity) -> Bool { lockedWindows(pid: app.pid).contains { $0.number == window.number && $0.bounds == window.bounds } }

  // A point read from a picture means nothing once the window is not the one in it.
  func requireUnchanged(app: AppIdentity) throws {
    guard matched == nil || isUnchanged(app: app) else {
      throw HelperError(code: "stale_element", message: "The window closed, moved or changed its size since its picture was read, so nothing was done. Try again.")
    }
  }
}

// The place an action names: by what it says, looked for until it is there, or by x and y.
func lockedPlace(_ prefix: String = "", app: AppIdentity, params: JSON, session: AgentSession) throws -> LockedPlace {
  guard let name = params["\(prefix)name"] as? String else {
    let window = try lockedWindow(app: app, params: params)
    let point = CGPoint(x: try number(params, "\(prefix)x"), y: try number(params, "\(prefix)y"))
    guard point.x >= 0, point.y >= 0, point.x <= window.bounds.width, point.y <= window.bounds.height else {
      throw HelperError(code: "out_of_window", message: "The point is outside the window (\(wholePoints(window.bounds.width))×\(wholePoints(window.bounds.height))).")
    }
    return LockedPlace(window: window, point: point)
  }
  let near = params["\(prefix)near"] as? String
  guard !plain(name).isEmpty, near.map({ !plain($0).isEmpty }) ?? true else {
    throw HelperError(code: "invalid_request", message: "\(prefix)name or \(prefix)near is empty.")
  }
  let seconds = min(max((params["timeout"] as? NSNumber)?.doubleValue ?? defaultFindSeconds, 0), maxFindSeconds)
  let deadline = Date().addingTimeInterval(seconds)
  while true {
    try requireStillLocked(app, session: session)
    let isLast = Date() >= deadline
    var closest: [RecognizedLine] = []
    var found: [(window: LockedWindow, line: RecognizedLine)] = []
    // What the front window is about to show must not be taken from another one that says the same.
    for window in try searchedWindows(app: app, params: params).prefix(isLast ? maxWindows : 1) {
      let lines = try recognizedLines(in: lockedImage(of: window))
      // Again, since the errors quote what the window says.
      try requireStillLocked(app, session: session)
      switch lockedMatch(name, near: near, in: lines) {
      case .one(let line): found.append((window, line))
      case .several(let lines):
        throw HelperError(code: "ambiguous", message: "\(lines.count) places in \"\(clamped(window.title))\" say \"\(name)\". Add near, or use click_at with one of these points:\n" + lines.map(\.shown).joined(separator: "\n"))
      case .none(let lines): closest += lines
      }
      // The front one goes first, as with elements.
      if found.count == 1, window.number == lockedWindows(pid: app.pid).first?.number { break }
    }
    guard found.count < 2 else {
      throw HelperError(code: "ambiguous", message: "Several windows say \"\(name)\": \(found.map { "\"\(clamped($0.window.title))\"" }.joined(separator: ", ")). Give window.")
    }
    if let (window, line) = found.first {
      let place = LockedPlace(window: window, point: line.center, matched: "the text \"\(line.text)\" in the picture of \"\(clamped(window.title))\"")
      // A sheet that slides in is somewhere else already.
      if place.isUnchanged(app: app) || isLast { return place }
    }
    guard !isLast || !found.isEmpty else {
      throw HelperError(code: "not_found", message: "No line of text in \(app.name)'s windows says just \"\(name)\"\(near.map { " near \"\($0)\"" } ?? "")."
        + (closest.isEmpty ? " Read the window with get_window_state." : " Closest:\n" + closest.prefix(5).map(\.shown).joined(separator: "\n")))
    }
    sleep(seconds: min(lookAgainSeconds, max(0, deadline.timeIntervalSinceNow)))
  }
}

// MARK: Seeing the effect

// The app's windows at one moment, as pictures. Their text is read only where the pictures differ.
struct LockedLook {
  let windows: [LockedWindow]
  let images: [CGWindowID: CGImage]

  init(windows: [LockedWindow], images: [CGWindowID: CGImage]) {
    self.windows = windows
    self.images = images
  }

  // Nil when windows cannot be captured, for example without Screen Recording. The window asked for is always in it.
  init?(app: AppIdentity, params: JSON = [:]) {
    // try?: a window that does not exist fails the action itself.
    let wanted = params["window"] == nil ? nil : (try? lockedWindow(app: app, params: params))?.number
    self.init(app: app, including: wanted.map { [$0] } ?? [])
  }

  init?(app: AppIdentity, including wanted: Set<CGWindowID>) {
    // An action goes on without a report of its effect, so it raises no question for the user.
    guard permissionState(.screenRecording) == .granted else { return nil }
    let windows = lockedWindows(pid: app.pid)
    let looked = windows.enumerated().filter { $0.offset < maxWindows || wanted.contains($0.element.number) }.map(\.element)
    // try?: a window that closed meanwhile, or cannot be captured, is only not compared.
    images = Dictionary(looked.compactMap { window in (try? lockedImage(of: window)).map { (window.number, $0) } }) { first, _ in first }
    self.windows = windows
    if images.isEmpty, !windows.isEmpty { return nil }
  }

  func shows(sameAs other: LockedLook) -> Bool {
    windows.map(\.number) == other.windows.map(\.number) && images.count == other.images.count && images.allSatisfy { number, image in
      other.images[number].map { pixels(of: $0) == pixels(of: image) } ?? false
    }
  }
}

private func pixels(of image: CGImage) -> Data? { image.dataProvider?.data as Data? }

// What the windows show now that they did not before the action, once they stay the same for a moment.
func lockedChange(app: AppIdentity, session: AgentSession, since before: LockedLook?) -> JSON {
  let unknown: JSON = ["unknown": true, "reason": "The screen is locked and the windows could not be captured. Take a screenshot to see the effect."]
  guard let before else { return unknown }
  let started = Date()
  var last = before
  var changed = false
  while true {
    sleep(seconds: frameGapSeconds)
    do {
      try requireStillLocked(app, session: session)
    } catch {
      return ["unknown": true, "reason": "Changes cannot be reported: \((error as? HelperError)?.message ?? error.localizedDescription)"]
    }
    guard let now = LockedLook(app: app, including: Set(before.images.keys)) else { return unknown }
    let isStill = now.shows(sameAs: last)
    last = now
    if !isStill { changed = true }
    let passed = Date().timeIntervalSince(started)
    if changed ? isStill || passed >= settleSeconds : passed >= effectSeconds { break }
  }
  return lockedReport(before: before, after: last, header: lockedHeader(app: app)) { image in
    // try?: a picture that cannot be read leaves only that it differs.
    try? recognizedLines(in: image)
  }
}

func lockedReport(before: LockedLook, after: LockedLook, header: String, read: (CGImage) -> [RecognizedLine]?) -> JSON {
  if after.shows(sameAs: before) { return ["changed": false] }
  var state: JSON = [:]
  var added: [String] = [], removed: [String] = [], places: [String] = []
  let known = Set(before.windows.map(\.number)), left = Set(after.windows.map(\.number))
  for window in after.windows {
    guard let image = after.images[window.number] else { continue }
    guard let earlier = before.images[window.number] else {
      if !known.contains(window.number) { state["new_window"] = ["\"\(clamped(window.title))\""] + (read(image) ?? []).prefix(maxNewWindowLines).map(\.shown) }
      continue
    }
    guard pixels(of: earlier) != pixels(of: image), let was = read(earlier), let now = read(image) else { continue }
    let change = textChange(from: was, to: now)
    if !change.added.isEmpty || !change.removed.isEmpty { places.append(window.title) }
    added += change.added
    removed += change.removed
  }
  if !added.isEmpty { state["added"] = Array(added.prefix(maxChangedLines)) }
  if !removed.isEmpty { state["removed"] = Array(removed.prefix(maxChangedLines)) }
  if added.count > maxChangedLines || removed.count > maxChangedLines { state["more_changes"] = true }
  if known != left { state["windows"] = header }
  guard !state.isEmpty else {
    if Set(before.images.keys) != Set(after.images.keys) {
      return ["unknown": true, "reason": "Not every window could be captured before and after the action. Take a screenshot to see the effect."]
    }
    // A selection, a check mark, or only a blinking cursor.
    return ["unknown": true, "reason": "The window looks different, but says the same. Take a screenshot to see what changed."]
  }
  if places.count == 1 { state["window"] = places[0] }
  state["changed"] = true
  return state
}

// The lines only one of the pictures has, whatever moved.
func textChange(from before: [RecognizedLine], to after: [RecognizedLine]) -> (added: [String], removed: [String]) {
  func only(_ lines: [RecognizedLine], without others: [RecognizedLine]) -> [RecognizedLine] {
    var counts = Dictionary(others.map { (plain($0.text), 1) }, uniquingKeysWith: +)
    return lines.filter { line in
      guard let count = counts[plain(line.text)], count > 0 else { return true }
      counts[plain(line.text)] = count - 1
      return false
    }
  }
  return (only(after, without: before).map(\.shown), only(before, without: after).map { "\"\(clamped($0.text))\"" })
}
