// Formatted text in pages (contenteditable), such as the message field of a chat: finding out that a field holds it and putting text
// into it so that the page hears of it. All of it is replaced, or text is added at the end or at the cursor. A place in it given by
// its words is not offered, since the value counts its breaks otherwise than the page does.

import AppKit
import ApplicationServices

private let letterSeconds = 0.6
// More letters than this take longer than the whole text at once.
private let mostKeysBeforeInserting = 80
// Chromium cuts a range at the end of the text, which is longer than the value by the empty lines the value leaves out.
private let pastAnyText = 10_000_000
private let mostElements = 4000

// Formatted text that was emptied still tells a line break, or a mark without a width that its editor keeps there.
func hasText(_ value: String) -> Bool { value.unicodeScalars.contains { !CharacterSet.newlines.contains($0) && !isMark($0) } }

// One empty line, and not several.
func isEmptyLine(_ value: String) -> Bool { !hasText(value) && value.count(where: \.isNewline) <= 1 }

func isMark(_ scalar: Unicode.Scalar) -> Bool { scalar == "\u{FEFF}" || scalar == "\u{200B}" }

// Whether the field is empty: one line without text and without a picture, which Chromium's value tells as a break.
private func isBlank(_ element: AXUIElement, _ value: String) -> Bool { isEmptyLine(value) && hasPicture(in: element) == false }

// Whether there is a picture after the last text, or with `anywhere` in any place. Nil where that is not known.
func hasPicture(in field: AXUIElement, anywhere: Bool = false) -> Bool? {
  var seen = 0, isWhole = true
  // From the end. Nil where neither a picture nor text has come yet.
  func walk(_ element: AXUIElement) -> Bool? {
    seen += 1
    guard seen < mostElements else {
      isWhole = false
      return nil
    }
    switch stringAttribute(element, kAXRoleAttribute) {
    case kAXImageRole: return true
    case kAXStaticTextRole: return !anywhere && hasText(textAttribute(element, kAXValueAttribute) ?? "") ? false : nil
    default:
      let children = readAttribute(element, kAXChildrenAttribute)
      if case .unreadable = children { isWhole = false }
      if case .value(let list) = children { for child in (list as? [AXUIElement] ?? []).reversed() where isWhole { if let found = walk(child) { return found } } }
      return nil
    }
  }
  return walk(field) ?? (isWhole ? false : nil)
}

// The value tells a picture as a break or not at all, and one at the edge of the text can stay when all of it is replaced.
func notingPicture(in element: AXUIElement, _ reply: JSON) -> JSON {
  let isLeft = reply["verified"] as? Bool == true ? hasPicture(in: element, anywhere: true) : false
  guard isLeft != false else { return reply }
  let doubt = isLeft == true ? "a picture that was in the field, such as an emoji, is still there" : "the field is too large to tell whether a picture was left in it"
  return reply.merging(["verified": false, "note": "The text is as given, but \(doubt). Look at it before going on."]) { $1 }
}

func hasLines(_ text: String) -> Bool { text.contains { $0.isNewline || $0 == "\t" } }

// Nil where the page did not answer, which must not pass for a plain field. After a write only the reading of it can say so.
func hasElements(_ element: AXUIElement) -> Bool? {
  switch readAttribute(element, kAXChildrenAttribute) {
  case .value(let children): !(children as? [AXUIElement] ?? []).isEmpty
  case .absent: false
  case .unreadable: nil
  }
}

// Once it has text, it has elements in it. An empty one looks just like an empty text area.
func isFormatted(_ element: AXUIElement) throws -> Bool {
  guard let isFormatted = hasElements(element) else {
    throw HelperError(code: "action_failed", message: "The page did not tell what kind of field this is, so nothing was done. Try again.")
  }
  return isFormatted
}

// WebKit tells an ordinary text area as one group of texts, like a single paragraph (macOS 27.3.1). The places in either are certain.
func isOnePiece(_ element: AXUIElement) -> Bool {
  let parts = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
  guard parts.count == 1, stringAttribute(parts[0], kAXRoleAttribute) == kAXGroupRole else { return false }
  return (attribute(parts[0], kAXChildrenAttribute) as? [AXUIElement] ?? []).allSatisfy { stringAttribute($0, kAXRoleAttribute) == kAXStaticTextRole }
}

// Chromium puts a value into formatted text and tells the page nothing, so the message shows and is never sent (Electron 44,
// macOS 27.3.1). Such a field gets its text as from the keyboard. An empty text area takes that as well.
func takesTypingOnly(_ element: AXUIElement, before: String) throws -> Bool {
  if try isFormatted(element) { return true }
  guard !hasText(before), let role = stringAttribute(element, kAXRoleAttribute) else { return false }
  return role != kAXTextFieldRole && textRoles.contains(role)
}

// A block of a larger document, as in Notion, shares its cursor and its selection with the blocks beside it. WebKit names what is
// around it only for such a one.
func requireNoBlock(_ element: AXUIElement) throws {
  guard let outermost = elementAttribute(element, "AXHighestEditableAncestor"), !CFEqual(outermost, element) else { return }
  throw HelperError(code: "not_settable", message: "This is a block of a larger document, so nothing was typed. Click it, look where the cursor is, and use type_text without a field.")
}

// MARK: WebKit's places

private func parameterized(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
  var answer: CFTypeRef?
  return AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &answer) == .success ? answer : nil
}

private func markerRange(_ value: CFTypeRef?) -> AXTextMarkerRange? {
  guard let value, CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
  return unsafeDowncast(value, to: AXTextMarkerRange.self)
}

private func markers(of element: AXUIElement, in field: AXUIElement) -> AXTextMarkerRange? {
  markerRange(parameterized(field, "AXTextMarkerRangeForUIElement", element))
}

// The first and the last text in it.
private func edgeTexts(of field: AXUIElement) -> (first: AXUIElement, last: AXUIElement)? {
  var seen = 0
  func text(in element: AXUIElement, fromEnd: Bool) -> AXUIElement? {
    seen += 1
    guard seen < mostElements else { return nil }
    if stringAttribute(element, kAXRoleAttribute) == kAXStaticTextRole { return textAttribute(element, kAXValueAttribute)?.isEmpty == false ? element : nil }
    let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    for child in fromEnd ? children.reversed() : children { if let found = text(in: child, fromEnd: fromEnd) { return found } }
    return nil
  }
  guard let first = text(in: field, fromEnd: false), let last = text(in: field, fromEnd: true) else { return nil }
  return (first, last)
}

let notInserted = HelperError(code: "action_failed", message: "The page did not take the text at a certain place, so nothing was typed. Try set_value with the whole text.")

// MARK: Putting text in

// Editors written in script keep their own cursor and follow the page's only while they have the focus; without it Quill's text went
// into the editor beside it (WebKit, macOS 27.3.1). The page gives it in the background too, without the app coming forward.
func focusInWebKit(_ element: AXUIElement, app: AppIdentity) throws {
  guard !boolAttribute(element, kAXFocusedAttribute) else { return }
  try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue)
  guard waitAsking(around: element, app: app, seconds: letterSeconds, until: { boolAttribute(element, kAXFocusedAttribute) }) else {
    throw HelperError(code: "action_failed", message: "The page did not give this field the focus, so nothing was typed. Press the field and try again.")
  }
}

// Puts text over what is selected in formatted text of WebKit, at its end without a `cursor`, or over all of it. WebKit's own call for
// it takes markers and needs no shown window (macOS 27.3.1). Nil where it is not offered.
func insertAtMarkers(_ text: String, _ element: AXUIElement, from before: String, at cursor: CFRange?, isWhole: Bool = false, app: AppIdentity) throws -> JSON? {
  guard let whole = markers(of: element, in: element) else { return nil }
  let end = AXTextMarkerRangeCopyEndMarker(whole)
  var place = AXTextMarkerRangeCreate(nil, end, end)
  if isWhole {
    // From the first letter to the last, since the paragraphs around them are the editor's own (Slate).
    guard let texts = edgeTexts(of: element), let first = markers(of: texts.first, in: element), let last = markers(of: texts.last, in: element) else { return nil }
    place = AXTextMarkerRangeCreate(nil, AXTextMarkerRangeCopyStartMarker(first), AXTextMarkerRangeCopyEndMarker(last))
    // Empty lines before and after them would stay.
    if before.first?.isNewline == true || before.hasSuffix("\n\n") { place = whole }
  } else if cursor != nil {
    guard let selected = markerRange(attribute(element, "AXSelectedTextMarkerRange")) else { throw notInserted }
    place = selected
  }
  let wanted = isWhole ? text : inserted(text, into: before, at: cursor).text
  try beginEffect()
  var answer: CFTypeRef?
  // The plain replacement fits the capitals of the text to those of the one before.
  let operation: [String: Any] = ["AXTextOperationMarkerRanges": [place], "AXTextOperationType": "TextOperationReplacePreserveCase",
                                  "AXTextOperationReplacementString": text, "AXTextOperationSmartReplace": false]
  let outcome = AXUIElementCopyParameterizedAttributeValue(element, "AXTextOperation" as CFString, operation as CFDictionary, &answer)
  if outcome == .cannotComplete { throw axFailure(outcome, "inserting the text") }
  guard outcome == .success, answer != nil else { return nil }
  let reply = try pageTextReply(element, wanted: wanted, before: before, isFormatted: true, app: app)
  // What replaced a text is selected then, and what is typed next would replace it.
  if reply["verified"] as? Bool == true, let now = markerRange(attribute(element, "AXSelectedTextMarkerRange")) {
    let last = AXTextMarkerRangeCopyEndMarker(now)
    try setAXAttribute(element, "AXSelectedTextMarkerRange", AXTextMarkerRangeCreate(nil, last, last))
  }
  return reply
}

// By keys, which arrive in turn with the text typed next. A cursor set by its place would stand before a last picture, such as an
// emoji. An arrow alone would select that picture in ProseMirror, and text would replace it.
private func postKeys(_ keys: [String], in element: AXUIElement, app: AppIdentity) throws {
  let check = focusCheck(for: element, app: app)
  for key in try keys.map(KeyCombination.parse) {
    try requireNoMenuKey(key, app: app)
    try check()
    try postKey(key, app: app)
  }
}

func moveCursorToEnd(of element: AXUIElement, app: AppIdentity) throws { try postKeys(["cmd+down"], in: element, app: app) }

// Text for a field of a page that has the focus, over all of it or at its end. AppKit gives it to that field as an input method
// does: the page hears of it, formatted text around it stays, and a break begins a new line without sending anything (Electron 44
// and Chrome 159; ProseMirror, Lexical, Slate, Quill and CodeMirror; macOS 27.3.1). Offsets count otherwise than the value does, so
// this is only used over all of the text. Nil for text that is as well typed, which also opens what an app offers on a key, such as
// names after an @.
func insertIntoPage(_ text: String, _ element: AXUIElement, from before: String, replacing: Bool, app: AppIdentity) throws -> JSON? {
  guard pageEngine(of: element) == .chromium, !text.isEmpty else { return nil }
  // One empty line, and not several with the cursor in one of them.
  let isEmpty = isBlank(element, before), isFormatted = try isFormatted(element)
  let isWhole = replacing || isEmpty && (before.isEmpty || isFormatted)
  guard replacing || hasLines(text) || isWhole && text.count > mostKeysBeforeInserting else { return nil }
  if isWhole {
    try focusCheck(for: element, app: app)()
    // An empty field takes nothing over a range that is longer than it.
    if try replaceText(CFRange(location: 0, length: isEmpty && before.allSatisfy(\.isNewline) ? 0 : pastAnyText), of: element, with: text) {
      let reply = typedReply("text_input", text, in: element, from: before, at: CFRange(location: 0, length: before.utf16.count), isWhole: true, app: app)
      // The cursor stays where it was, while what is typed next belongs after the text.
      guard reply["verified"] as? Bool == true else { return reply }
      do { try moveCursorToEnd(of: element, app: app) } catch let error as HelperError where error.code == "action_failed" {
        return reply.merging(["verified": false, "note": "The text is in, but the field lost the focus, so what is typed next would not follow it."]) { $1 }
      }
      return reply
    }
  }
  guard hasLines(text) else { return nil }
  if hasText(before) || isFormatted { throw needsOneLine }
  // A plain text area, or a field that shows only now that it is none.
  let wanted = replacing ? text : before + text
  let outcome = try setAXAttribute(element, kAXValueAttribute, wanted as NSString)
  guard outcome == .success else { throw axFailure(outcome, "inserting the text") }
  let reply = try pageTextReply(element, wanted: wanted, before: before, app: app)
  if hasElements(element) == true {
    try empty(element, app: app)
    throw needsOneLine
  }
  return reply
}

let needsOneLine = HelperError(code: "invalid_request", message: "Here in formatted text only keys are certain to go to the right place, so give it one line at a time. press_key shift+return mostly begins a new line there without sending anything. set_value replaces all of the text and takes several lines.")

private func waitForPageText(of element: AXUIElement, app: AppIdentity, until isRight: (String) -> Bool) -> Bool {
  waitAsking(around: element, app: app, seconds: letterSeconds) { textAttribute(element, kAXValueAttribute).map(isRight) ?? false }
}

// Nil for a plain field, which takes its text as a value.
func setFormattedText(_ element: AXUIElement, to text: String, app: AppIdentity) throws -> JSON? {
  guard let role = stringAttribute(element, kAXRoleAttribute), textRoles.contains(role), var before = textAttribute(element, kAXValueAttribute) else { return nil }
  if before == text { return ["delivery": "unchanged", "verified": true] }
  if !hasText(before), !before.isEmpty, try !isFormatted(element) {
    // Breaks alone: nothing tells a plain text area from formatted text that was emptied, and in either they go this way.
    try empty(element, app: app) { $0.isEmpty }
    if text.isEmpty { return ["delivery": "accessibility", "verified": true] }
    before = ""
  }
  if text.isEmpty, isBlank(element, before) { return ["delivery": "unchanged", "verified": true] }
  guard try takesTypingOnly(element, before: before) else { return nil }
  return try replaceAll(element, before, with: text, app: app)
}

private func replaceAll(_ element: AXUIElement, _ before: String, with text: String, app: AppIdentity) throws -> JSON {
  try focusForKeys(element, app: app)
  if let reply = try insertIntoPage(text, element, from: before, replacing: true, app: app) { return reply }
  let isBlank = isBlank(element, before)
  try requireTextForKeys(text)
  if !isBlank { try postKeys(["cmd+down", "cmd+shift+up"] + (text.isEmpty ? ["delete"] : []), in: element, app: app) }
  if !text.isEmpty { try postCheckedText(text, app: app, check: focusCheck(for: element, app: app)) }
  return typedReply("key_events", text, in: element, from: before, at: CFRange(location: 0, length: before.utf16.count), isWhole: true, app: app)
}

// An empty field of formatted text for one line looks like a plain one until it holds the value, which the page has not heard of.
// It is emptied then and typed into. Nil for a plain field.
func retypeFormatted(_ element: AXUIElement, _ text: String, app: AppIdentity) throws -> JSON? {
  guard hasText(text), hasElements(element) == true else { return nil }
  try empty(element, app: app)
  return try replaceAll(element, "", with: text, app: app)
}

private func empty(_ element: AXUIElement, app: AppIdentity, until isEmpty: (String) -> Bool = { !hasText($0) }) throws {
  let outcome = try setAXAttribute(element, kAXValueAttribute, "" as NSString)
  guard outcome == .success, waitForPageText(of: element, app: app, until: isEmpty) else {
    throw HelperError(code: "outcome_unknown", message: "The field shows the text, but the page did not hear of it. Read the state before trying again.")
  }
}

// Taking the focus may move the selection. A field of Chromium's gets its cursor at the start with it, while text without a cursor
// of its own belongs at the end.
func focusForTyping(_ element: AXUIElement, holding before: String?, over left: LeftSelection?, app: AppIdentity) throws {
  let hadFocus = boolAttribute(element, kAXFocusedAttribute)
  // Focused or not, the app's keys may go to another window or to its toolbar.
  try focusForKeys(element, app: app)
  if let left { return try left.requireStill(in: element) }
  guard !hadFocus, let before, pageEngine(of: element) == .chromium, !isBlank(element, before) else { return }
  try moveCursorToEnd(of: element, app: app)
}
