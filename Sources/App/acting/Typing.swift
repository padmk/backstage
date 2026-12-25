// Typing text: where it goes, by which route, and whether the field shows all of it afterwards.

import AppKit
import ApplicationServices

func requireTextForKeys(_ text: String) throws {
  // Return may submit a form and Tab moves the focus, so these never go out as a side effect of text. AppKit takes other control
  // characters for commands too, such as U+0003 for Enter and U+001B for Escape.
  if text.contains(where: \.isNewline) || text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
    throw HelperError(code: "invalid_request", message: "This route sends keys, so line breaks, tabs and other control characters are refused. Give the field, as role: TextArea or its name, which takes several lines, or use press_key for them.")
  }
}

private func requireFocus(in window: AXUIElement, app: AppIdentity) throws {
  let own = focusedElement(of: app).flatMap { stringAttribute($0, kAXRoleAttribute) == kAXWindowRole ? $0 : elementAttribute($0, kAXWindowAttribute) }
  guard let own, CFEqual(own, window) else {
    throw HelperError(code: "action_failed", message: "The app's focus is not in that window, so nothing was typed. Give the field by name or element.")
  }
}

let textNotShown = HelperError(code: "outcome_unknown", message: "The app accepted the text, but the field still shows the old value. Read the state before trying again.")

// Once text may have arrived, no later route runs, so nothing is inserted twice.
func typeText(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let text = try nonEmptyString(params, "text")
  guard params["element"] != nil else {
    try requireTextForKeys(text)
    // Keys go wherever the app's focus is, which must be in the window asked for.
    if params["window"] != nil { try requireFocus(in: selectWindow(applicationElement(app), params: params), app: app) }
    try prepareInput(app: app, window: nil)
    try postCheckedText(text, app: app, check: secretCheck(for: focusedElement(of: app), app: app))
    waitForPanel(of: app, toShow: text)
    return ["delivery": "key_events", "verified": false]
  }
  let element = try elements.element(params)
  let isSecure = isSecureField(element)
  let isSingleLine = isSecure || singleLineRoles.contains(stringAttribute(element, kAXRoleAttribute) ?? "")
  if isSingleLine, text.contains(where: \.isNewline) {
    throw HelperError(code: "invalid_request", message: "This field holds one line. Use press_key with return to submit it.")
  }

  let before = isSecure ? nil : textAttribute(element, kAXValueAttribute)
  // The app said it took the text, which does not show yet.
  var mayHaveArrived = false
  let engine = pageEngine(of: element)
  if engine != nil { try requireNoBlock(element) }
  let left = takeSelection(in: app, of: session, onlyIn: element)
  if let engine, let before, let typed = try typeIntoPage(element, text: text, before: before, in: engine, app: app, over: left) { return typed }
  if engine == nil, let before {
    // Another agent may have selected something else in the field meanwhile.
    try left?.requireStill(in: element)
    // An unfocused one-line field is focused and given the text at its end through its editor, since a value
    // written around the editor may only show while the app keeps the old one.
    // Focusing may select all of it, so the text goes in as a selection only once the cursor is at the end.
    var cursorKnown = true
    if isSingleLine, !boolAttribute(element, kAXFocusedAttribute) {
      try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue)
      sleep(seconds: 0.05)
      var end = CFRange(location: (before as NSString).length, length: 0)
      if boolAttribute(element, kAXFocusedAttribute) {
        cursorKnown = try AXValueCreate(.cfRange, &end).map {
          try setAXAttribute(element, kAXSelectedTextRangeAttribute, $0) == .success
        } ?? false
      }
    }
    if cursorKnown, isSettable(element, kAXSelectedTextAttribute) {
      let selectedBefore = textAttribute(element, kAXSelectedTextAttribute), place = selectedRange(of: element)
      let outcome = try setAXAttribute(element, kAXSelectedTextAttribute, text as NSString)
      if outcome == .cannotComplete { throw axFailure(outcome, "inserting the text") }
      if outcome == .success {
        // Replacing a selection with the same text leaves the value as it was.
        if selectedBefore == text { return ["delivery": "accessibility", "verified": false] }
        switch watchValue(of: element, from: before as NSString, app: app) {
        case .changed, .reached:
          return typedReply("accessibility", text, in: element, from: before, at: place, app: app)
        case .unreadable:
          return unreadableReply("accessibility")
        case .unchanged:
          // Only an unfocused one-line field is known to answer success and change nothing.
          if !isSingleLine || boolAttribute(element, kAXFocusedAttribute) {
            throw HelperError(code: "outcome_unknown", message: "The app accepted the text, but the element still shows the old value. Read the state before trying again.")
          }
          mayHaveArrived = true
        }
      }
    }
    // Only plain one-line fields, because writing a document's value would lose its formatting, and only
    // unfocused ones, because a focused field has a cursor that keys can respect.
    if isSingleLine, !boolAttribute(element, kAXFocusedAttribute), isSettable(element, kAXValueAttribute) {
      let appended = before + text
      let outcome = try setAXAttribute(element, kAXValueAttribute, appended as NSString)
      if outcome == .cannotComplete { throw axFailure(outcome, "inserting the text") }
      if outcome == .success {
        switch watchValue(of: element, from: before as NSString, until: appended as NSString, app: app) {
        case .reached:
          return ["delivery": "value_appended_at_end", "verified": true]
        case .changed:
          return ["delivery": "value_appended_at_end", "verified": false, "note": "The field changed but does not show the whole text as typed. Read it before going on."]
        case .unreadable:
          return unreadableReply("value_appended_at_end")
        case .unchanged:
          throw textNotShown
        }
      }
    }
  }

  guard !mayHaveArrived else {
    throw textNotShown
  }
  if engine != .chromium || before == nil { try requireTextForKeys(text) }
  try focusForTyping(element, holding: before, over: left, app: app)
  if engine == .chromium, let before {
    if let reply = try insertIntoPage(text, element, from: before, replacing: false, app: app) { return reply }
    if hasLines(text) { throw needsOneLine }
  }
  // Where the cursor stands in formatted text is not told in a way that fits its value.
  let isAnywhere = left == nil && engine != nil && hasElements(element) == true
  let place = before == nil || isAnywhere ? nil : left?.range ?? selectedRange(of: element)
  try postCheckedText(text, app: app, check: focusCheck(for: element, app: app))
  guard let before else { return ["delivery": "key_events", "verified": false] }
  return typedReply("key_events", text, in: element, from: before, at: place, isAnywhere: isAnywhere, app: app)
}

// MARK: What was typed

private let typedTextSeconds = 3.0
private let typedTextPause = 0.05
private let mostSecondsPerKey = 0.02
// Keys arrive one after another, so a text that has stopped changing for so many looks is what it will be.
private let steadyLooks = 8
private let unchangedLooks = 20
private let straightQuotes: [Character: Character] = ["“": "\"", "”": "\"", "„": "\"", "‘": "'", "’": "'"]

private func plainQuotes(_ text: String) -> String { String(text.unicodeScalars.filter { !isMark($0) }.map(Character.init).map { straightQuotes[$0] ?? $0 }) }

// Without what apps change by themselves: the kind of a space, the shape of a quotation mark, and how many breaks stand between lines.
private func linesOf(_ text: String, withEmpty: Bool = false) -> [String] {
  plainQuotes(text).split(omittingEmptySubsequences: !withEmpty, whereSeparator: \.isNewline).map { String($0.map { $0.isWhitespace ? " " : $0 }) }
}

private func letters(_ text: String) -> String { plainQuotes(text).filter { !$0.isWhitespace } }

// Spaces and breaks alone have nothing else to be known by, so they must stand as they were given. An editor keeps a break in an
// empty field and at the end. Nil for a text with letters.
func showsBlank(_ wanted: String, in now: String) -> Bool? {
  guard letters(wanted).isEmpty else { return nil }
  let lines = linesOf(now, withEmpty: true), wantedLines = linesOf(wanted, withEmpty: true)
  return wanted.isEmpty ? isEmptyLine(now) : lines == wantedLines || lines == wantedLines + [""]
}

// Whether what the field shows now has the whole of the typed text, which it did not have before. With `isWhole` it must have
// nothing else than that. An app may add to the text by itself, such as the rest of a word, but one that shows less has cut it, and
// what stood before and after it must still do so. With `wraps`, as in a terminal, a long line breaks where the window ends.
func showsTyped(_ text: String, in now: String, from before: String, at place: CFRange?, isWhole: Bool = false, wraps: Bool = false) -> Bool {
  guard now != before else { return false }
  let wanted = inserted(text, into: before, at: place).text
  // Fast path: exact UTF-8 match avoids full-document normalization on long fields.
  if now.utf8.elementsEqual(wanted.utf8) { return true }
  // An editor may put a space into an empty line, which counts only where spaces were typed.
  let isBlank = letters(text).isEmpty
  func withText(_ lines: [String]) -> [String] { isBlank ? lines : lines.filter { !$0.allSatisfy(\.isWhitespace) } }
  if let isShown = showsBlank(wanted, in: now) { return isShown }
  let lines = withText(linesOf(now)), wantedLines = withText(linesOf(wanted))
  if lines == wantedLines { return true }
  // Two lines that became one are other text, however the breaks are told.
  guard !isWhole, !isBlank, lines.count >= wantedLines.count else { return false }
  // The same letters on as many lines stand at another break.
  if letters(now) == letters(wanted) { return wraps && lines.count > wantedLines.count }
  // Beside what should have been replaced, the new text shows as well.
  if let place, place.length > 0 { return false }
  func isShown(_ plain: (String) -> String) -> Bool {
    let typed = plain(text), shown = plain(now)
    guard shown.count >= plain(wanted).count else { return false }
    let whole = before as NSString
    if let place, place.location >= 0, place.length >= 0, place.location + place.length <= whole.length {
      let start = plain(whole.substring(to: place.location)), end = plain(whole.substring(from: place.location + place.length))
      return shown.hasPrefix(start) && shown.hasSuffix(end) && shown.dropFirst(start.count).dropLast(end.count).contains(typed)
    }
    func count(in whole: String) -> Int { occurrences(of: typed, in: whole, prefix: "", suffix: "").count }
    return count(in: shown) > count(in: plain(before))
  }
  return isShown { withText(linesOf($0)).joined(separator: "\n") } || wraps && isShown(letters)
}

// The letters of a text, each with whether a space or break stands before it, and whether one ends it.
private func spaced(_ text: String) -> (letters: [Character], gaps: [Bool]) {
  var letters: [Character] = [], gaps = [false]
  for character in plainQuotes(text) {
    if character.isWhitespace { gaps[letters.count] = true } else { letters.append(character); gaps.append(false) }
  }
  return (letters, gaps)
}

// Whether the field shows the text once more, wherever that is, and still all that was there. How many breaks and spaces stand
// between two words does not count, but one that was typed may not be missing.
func showsAdded(_ text: String, in now: String, from before: String) -> Bool {
  let (typed, gaps) = spaced(text), (shown, shownGaps) = spaced(now), old = spaced(before).letters
  guard !typed.isEmpty, shown.count == old.count + typed.count else { return false }
  let start = zip(shown, old).prefix { $0 == $1 }.count, end = zip(shown.reversed(), old.reversed()).prefix { $0 == $1 }.count
  guard old.count - end <= start else { return false }
  // An editor may leave out a space at the very start or end of the field.
  return (old.count - end...start).contains { place in
    shown[place..<place + typed.count].elementsEqual(typed) && gaps.indices.allSatisfy { index in
      !gaps[index] || shownGaps[place + index] || place + index == 0 || place + index == shown.count
    }
  }
}

// A field that could be read before may have been made anew after a part of the text.
func unreadableReply(_ delivery: String) -> JSON {
  ["delivery": delivery, "verified": false, "note": "The field cannot be read any more, so nothing tells what it took. Read the window before going on."]
}

// A field can take a part of the text only, and what is sent next would go off without the rest.
func typedReply(_ delivery: String, _ text: String, in element: AXUIElement, from before: String, at place: CFRange?, isAnywhere: Bool = false, isWhole: Bool = false, app: AppIdentity) -> JSON {
  let wraps = pageEngine(of: element) == nil && stringAttribute(element, kAXRoleAttribute) == kAXTextAreaRole
  var last = before, same = 0, isAsked = false
  // Other text may come into the field without an end, such as what a program in a terminal prints.
  let latest = Date().addingTimeInterval(typedTextSeconds + Double(text.count) * mostSecondsPerKey)
  var end = Date().addingTimeInterval(typedTextSeconds)
  repeat {
    // The first letters may show before the page is asked and all others only after.
    if isAsked { askForChanges(around: element, app: app) }
    isAsked = true
    guard let now = textAttribute(element, kAXValueAttribute) else { return unreadableReply(delivery) }
    if showsTyped(text, in: now, from: before, at: place, isWhole: isWhole, wraps: wraps) || isAnywhere && showsAdded(text, in: now, from: before) { return ["delivery": delivery, "verified": true] }
    // Dots are the same ones for another text as long.
    if isMasked(now, for: inserted(text, into: before, at: place).text) { return ["delivery": delivery, "verified": false] }
    same = now == last ? same + 1 : 0
    if same == 0 { end = Date().addingTimeInterval(typedTextSeconds) }
    last = now
    if same >= (now == before ? unchangedLooks : steadyLooks) { break }
    sleep(seconds: typedTextPause)
  } while Date() < min(end, latest)
  // The same text over itself changes nothing.
  if last == before, inserted(text, into: before, at: place).text == before { return ["delivery": delivery, "verified": false] }
  return ["delivery": delivery, "verified": false,
          "note": last == before ? "The field does not show the text that was typed. Read it before going on." : "The field changed but does not show the whole text as typed. Read it before going on."]
}
