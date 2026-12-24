// Reading and selecting text by what it says, so an agent can read a long value in full and replace or insert at
// an exact place with type_text instead of rewriting the whole value. Accessibility counts text in UTF-16 units.

import AppKit
import ApplicationServices

// Where text occurs between prefix and suffix, as UTF-16 ranges of the text alone. The search compares UTF-16 units
// as given, so an accent written as its own character never lands inside another one.
func occurrences(of text: String, in value: String, prefix: String, suffix: String) -> [NSRange] {
  let haystack = value as NSString
  let needle = prefix + text + suffix
  var found: [NSRange] = []
  var from = 0
  while from < haystack.length {
    let match = haystack.range(of: needle, options: .literal, range: NSRange(location: from, length: haystack.length - from))
    guard match.location != NSNotFound else { break }
    found.append(NSRange(location: match.location + (prefix as NSString).length, length: (text as NSString).length))
    from = match.location + 1
  }
  return found
}

func isSelected(_ range: CFRange, in element: AXUIElement) -> Bool { selectedRange(of: element).map { $0.location == range.location && $0.length == range.length } ?? false }

func selectedRange(of element: AXUIElement) -> CFRange? {
  guard let value = axValue(attribute(element, kAXSelectedTextRangeAttribute)) else { return nil }
  var range = CFRange()
  return AXValueGetValue(value, .cfRange, &range) ? range : nil
}

// The one place the text is at, as the selection it stands for.
private func rangeOf(_ text: String, in value: String, prefix: String, suffix: String, place: String) throws -> CFRange {
  let matches = occurrences(of: text, in: value, prefix: prefix, suffix: suffix)
  guard let match = matches.first else {
    throw HelperError(code: "text_not_found", message: "The element's text does not contain that text\(prefix.isEmpty && suffix.isEmpty ? "" : " with that prefix and suffix").")
  }
  guard matches.count == 1 else {
    throw HelperError(code: "ambiguous_text", message: "The text occurs \(matches.count) times. Add prefix or suffix text around it so it occurs once.")
  }
  let start = match.location
  let length = match.length
  switch place {
  case "before": return CFRange(location: start, length: 0)
  case "after": return CFRange(location: start + length, length: 0)
  default: return CFRange(location: start, length: length)
  }
}

// What select_text left in a field, for the text that comes next. Another agent may have worked in it meanwhile.
struct LeftSelection {
  let field: AXUIElement
  let start: ProcessStart?
  let text: String
  let range: CFRange

  func requireStill(in element: AXUIElement) throws {
    guard isSelected(range, in: element), textAttribute(element, kAXValueAttribute).map({ $0.utf16.elementsEqual(text.utf16) }) == true else {
      throw HelperError(code: "action_failed", message: "The field or its selection has changed since its text was selected, so nothing was typed. Select it again.")
    }
  }
}

// It counts once, and only for the process it was made in.
@discardableResult
func takeSelection(in app: AppIdentity, of session: AgentSession, onlyIn field: AXUIElement? = nil) -> LeftSelection? {
  session.lock.withLock {
    guard let left = session.selections[app.pid], left.start != app.processStart || field.map({ CFEqual($0, left.field) }) ?? true else { return nil }
    session.selections[app.pid] = nil
    return left.start == app.processStart ? left : nil
  }
}

func selectText(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let element = try elements.element(params)
  let text = try nonEmptyString(params, "text")
  let prefix = params["prefix"] as? String ?? ""
  let suffix = params["suffix"] as? String ?? ""
  let place = params["place"] as? String ?? "select"
  guard ["select", "before", "after"].contains(place) else {
    throw HelperError(code: "invalid_request", message: "place must be select, before or after.")
  }
  guard !isSecureField(role: stringAttribute(element, kAXRoleAttribute), subrole: readAttribute(element, kAXSubroleAttribute)) else {
    throw HelperError(code: "invalid_request", message: "Text in a secure field cannot be selected.")
  }
  if let engine = pageEngine(of: element), try isFormatted(element), engine != .webKit || !isOnePiece(element) {
    throw HelperError(code: "not_settable", message: "This is formatted text in a page, where no place is certain, so nothing was selected. set_value replaces all of it and type_text adds at its end. To type elsewhere, click the place and use type_text without a field.")
  }
  // The field gets the focus first, inside the app, so a key sent next goes to it. A one-line field has a selection only then, and
  // taking the focus may select all of it.
  var isFocused = true
  if isSettable(element, kAXFocusedAttribute) {
    do { try focusForKeys(element, app: app) } catch let error as HelperError where error.code == "action_failed" { isFocused = false }
  }
  guard let value = textAttribute(element, kAXValueAttribute), isSettable(element, kAXSelectedTextRangeAttribute) else {
    throw HelperError(code: "not_settable", message: "This element has no text selection that can be set.")
  }
  takeSelection(in: app, of: session)
  var range = try rangeOf(text, in: value, prefix: prefix, suffix: suffix, place: place)
  guard let rangeValue = AXValueCreate(.cfRange, &range) else {
    throw HelperError(code: "action_failed", message: "Could not describe the range.")
  }
  let outcome = try setAXAttribute(element, kAXSelectedTextRangeAttribute, rangeValue)
  guard outcome == .success else { throw axFailure(outcome, "selecting the text") }
  // Typing into a selection the app did not take would change the wrong text, so an unconfirmed one stops here.
  // A page shows it a few milliseconds later.
  guard waitAsking(around: element, app: app, seconds: 0.5, until: { isSelected(range, in: element) }) else {
    throw HelperError(code: "action_failed", message: "The app did not confirm the selection, so nothing should be typed into it. Read the state and try again.")
  }
  let left = LeftSelection(field: element, start: app.processStart, text: value, range: range)
  session.lock.withLock { session.selections[app.pid] = left }
  var reply: JSON = ["delivery": "accessibility", "verified": true, "selection": ["start": range.location, "length": range.length] as JSON]
  if !isFocused { reply["note"] = "The text is selected, but the field did not take the focus: a key would go elsewhere. type_text with this field's name still works." }
  return reply
}

// The whole text of an element, or a part of it, where the tree shows only its start. Offsets count UTF-16 units,
// as select_text reports them.
private let maxReadLength = 50_000
private let maxLinkLength = 2000

func readText(app: AppIdentity, params: JSON, session: AgentSession) throws -> JSON {
  let element = try session.table.element(integer(params, "element"), pid: app.pid)
  guard !isSecureField(role: stringAttribute(element, kAXRoleAttribute), subrole: readAttribute(element, kAXSubroleAttribute)) else {
    throw HelperError(code: "invalid_request", message: "A secure field's value is never shown.")
  }
  // An element without a text value, such as a message bubble that carries its text as the label, gives its label,
  // the one the tree shows.
  let value: String
  var source = "value"
  if let text = stringAttribute(element, kAXValueAttribute) {
    value = text
  } else if let label = stringAttribute(element, kAXTitleAttribute) ?? stringAttribute(element, kAXDescriptionAttribute) {
    value = label
    source = "label"
  } else if textAttribute(element, kAXValueAttribute) != nil {
    value = ""
  } else {
    throw HelperError(code: "no_text", message: "This element has no text value and no label.")
  }
  let units = Array(value.utf16)
  let requested = min(max(params["start"] as? Int ?? 0, 0), units.count)
  let length = min(max(params["length"] as? Int ?? maxReadLength, 0), maxReadLength, units.count - requested)
  // A cut inside a surrogate pair would not decode: the start moves back and the end forward to whole characters.
  var start = requested
  if start > 0, start < units.count, UTF16.isTrailSurrogate(units[start]) { start -= 1 }
  var end = min(requested + length, units.count)
  if end < units.count, end > 0, UTF16.isTrailSurrogate(units[end]) { end += 1 }
  let text = String(decoding: units[start..<end], as: UTF16.self)
  var result: JSON = ["text": text, "start": start, "length": end - start, "total": units.count, "source": source]
  if end < units.count { result["more"] = true }
  if let link = attribute(element, kAXURLAttribute) as? URL {
    let address = link.absoluteString
    // A page can hold a whole picture in one.
    result[address.count > maxLinkLength ? "url_start" : "url"] = String(address.prefix(maxLinkLength))
  }
  return result
}
