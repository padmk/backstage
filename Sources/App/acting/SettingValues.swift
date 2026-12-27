// Setting the value of a field, a slider or a pop-up button, and watching what the app makes of it.

import AppKit
import ApplicationServices

private let valueWatchChecks = 10
private let valueWatchInterval = 0.05
private let steadyValueChecks = 4

func setValue(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let element = try elements.element(params)
  let text = try string(params, "value")
  takeSelection(in: app, of: session, onlyIn: element)
  let foreground = params["foreground"] as? Bool == true
  let writable = isSettable(element, kAXValueAttribute)
  let engine = pageEngine(of: element)
  if engine != nil { try requireNoBlock(element) }
  if let engine, !foreground, let set = try setPageControl(element, to: text, in: engine, app: app) { return set }
  // Qt offers its closed list only by a menu, and does not let it have the focus.
  if !foreground, isQtElement(element, named: "QComboBox") {
    if stringAttribute(element, kAXTitleAttribute) == text { return ["delivery": "unchanged", "verified": true] }
    throw choiceNeedsMenu
  }
  if foreground || (!writable && stringAttribute(element, kAXRoleAttribute) == kAXPopUpButtonRole) {
    let select = { try selectPopUpValue(text, control: element, app: app, session: session, foreground: foreground) }
    return try foreground ? UsersView.whileForward(app.pid, select) : select()
  }
  guard writable else {
    throw HelperError(code: "not_settable", message: "This element's value cannot be set. Try type_text.")
  }
  let before = attribute(element, kAXValueAttribute)
  if isSecureField(element) { return try engine == .webKit ? setWebKitSecret(element, to: text, app: app) : setSecret(element, to: text, inPage: engine != nil) }
  if engine == .webKit {
    if let set = try setWebKitText(element, to: text, app: app) { return notingPicture(in: element, set) }
    // WebKit puts a value into the field that has the focus, whatever field it was given for (macOS 27.3.1).
    if !(before is NSNumber) { try focusInWebKit(element, app: app) }
  }
  if engine == .chromium, let set = try setFormattedText(element, to: text, app: app) { return notingPicture(in: element, set) }
  if engine == nil, let typed = try replaceThroughFieldEditor(element, with: text, before: before) { return typed }
  let value: CFTypeRef
  let parsed = Double(text).flatMap { $0.isFinite ? $0 : nil }
  // Qt tells the number of a slider as a text, and takes any other text for 0.
  if let current = before as? Date {
    guard let date = date(from: text, keeping: current) else {
      throw HelperError(code: "invalid_request", message: "This element takes a date and time such as 2026-01-31 14:30, or one of the two, not \(text).")
    }
    value = date as NSDate
  } else if before is NSNumber || [kAXSliderRole, kAXIncrementorRole].contains(stringAttribute(element, kAXRoleAttribute)) {
    guard let parsed else { throw HelperError(code: "invalid_request", message: "This element takes a number, not \(text).") }
    // WebKit tells the number of a slider as one and takes it only as a text (macOS 27.3.1).
    value = before is NSNumber && engine != .webKit ? NSNumber(value: parsed) : text as NSString
  } else {
    value = text as NSString
  }
  let outcome = try setAXAttribute(element, kAXValueAttribute, value)
  guard outcome == .success else { throw axFailure(outcome, "setting the value") }
  // A number given as text reads back as a number, and WebKit's as a Float.
  let expected: CFTypeRef = if before is NSNumber, let parsed { NSNumber(value: engine == .webKit ? Double(Float(parsed)) : parsed) } else { value }
  if sameValue(before, expected), sameValue(attribute(element, kAXValueAttribute), expected) { return ["delivery": "unchanged", "verified": true] }
  switch watchValue(of: element, from: before, until: expected, app: app) {
  case .reached:
    if engine == .chromium, !hasText(before as? String ?? ""), let typed = try retypeFormatted(element, text, app: app) { return typed }
    return ["delivery": "accessibility", "verified": true]
  // Qt does not mark a password field and shows a dot for each character, the same ones for another text as long.
  case .unchanged where isMasked(attribute(element, kAXValueAttribute) as? String, for: text),
       .changed where isMasked(attribute(element, kAXValueAttribute) as? String, for: text):
    return ["delivery": "accessibility", "verified": false]
  case .unchanged:
    throw HelperError(code: "outcome_unknown", message: "The app accepted the value, but the element still shows the old one. Read the state before trying again.")
  case .unreadable:
    return unreadableReply("accessibility")
  case .changed:
    // The app stored something else, for example by limiting a number.
    return ["delivery": "accessibility", "verified": false, "value": describeValue(attribute(element, kAXValueAttribute)) ?? ""]
  }
}

// A text field's own value is only what it shows: many apps, SwiftUI's among them, take text only through the
// field's editor, as typing gives it, so a value set directly can show while the app keeps the old one. A one-line
// field is therefore focused inside its window (the app stays in the background) and its whole text replaced as a
// selection. Nil when the field cannot be reached that way, so the value is set directly instead.
private func replaceThroughFieldEditor(_ element: AXUIElement, with text: String, before: AnyObject?) throws -> JSON? {
  guard let current = before as? String, singleLineRoles.contains(stringAttribute(element, kAXRoleAttribute) ?? ""),
    !isSecureField(element) else { return nil }
  // Before anything is selected, which text typed next would replace.
  if current == text { return ["delivery": "unchanged", "verified": true] }
  if !boolAttribute(element, kAXFocusedAttribute) {
    try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue)
    sleep(seconds: 0.05)
  }
  guard boolAttribute(element, kAXFocusedAttribute), isSettable(element, kAXSelectedTextRangeAttribute),
    isSettable(element, kAXSelectedTextAttribute) else { return nil }
  var everything = CFRange(location: 0, length: (current as NSString).length)
  guard let range = AXValueCreate(.cfRange, &everything),
    try setAXAttribute(element, kAXSelectedTextRangeAttribute, range) == .success else { return nil }
  let outcome = try setAXAttribute(element, kAXSelectedTextAttribute, text as NSString)
  guard outcome == .success else { throw axFailure(outcome, "setting the value") }
  switch watchValue(of: element, from: current as NSString, until: text as NSString) {
  case .reached:
    return ["delivery": "accessibility", "verified": true]
  case .unreadable:
    return unreadableReply("accessibility")
  case .unchanged:
    throw HelperError(code: "outcome_unknown", message: "The app accepted the value, but the element still shows the old one. Read the state before trying again.")
  case .changed:
    return ["delivery": "accessibility", "verified": false, "value": describeValue(attribute(element, kAXValueAttribute)) ?? ""]
  }
}

private func sameValue(_ first: AnyObject?, _ second: AnyObject?) -> Bool {
  guard let first, let second else { return first == nil && second == nil }
  return CFEqual(first, second)
}

enum ValueWatch {
  case reached, changed, unchanged, unreadable
}

// Apps may apply a change a moment after accepting it. Stops early once the value differs from `before`,
// or, when a target is given, once it matches the target.
// A page that nobody sees tells a change only when it is asked.
func watchValue(of element: AXUIElement, from before: AnyObject?, until target: AnyObject? = nil, app: AppIdentity? = nil) -> ValueWatch {
  var outcome = ValueWatch.unchanged
  var latest: AnyObject?
  var sameChecks = 0
  for _ in 0..<valueWatchChecks {
    let current = attribute(element, kAXValueAttribute)
    sameChecks = current != nil && sameValue(current, latest) ? sameChecks + 1 : 1
    latest = current
    if current == nil, before != nil {
      outcome = .unreadable
    } else if let target, sameValue(current, target) {
      return .reached
    } else if !sameValue(current, before) {
      // Another value than the one given that stays, such as a number the app limited, is what it will be.
      if target == nil || sameChecks == steadyValueChecks { return .changed }
      outcome = .changed
    } else {
      outcome = .unchanged
    }
    if let app { askForChanges(around: element, app: app) }
    sleep(seconds: valueWatchInterval)
  }
  return outcome
}

// A secure field cannot be read back. A SwiftUI one shows a value set without the focus and keeps it from the app (macOS 27.3.1).
func setSecret(_ element: AXUIElement, to text: String, inPage: Bool) throws -> JSON {
  var isSure = inPage || boolAttribute(element, kAXFocusedAttribute)
  if !isSure {
    // Taken at its word: the first time in an app's life the field has the focus and does not say so.
    isSure = try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue) == .success
    sleep(seconds: 0.05)
  }
  let outcome = try setAXAttribute(element, kAXValueAttribute, text as NSString)
  guard outcome == .success else { throw axFailure(outcome, "setting the value") }
  var reply: JSON = ["delivery": "accessibility", "verified": false]
  if !isSure { reply["note"] = "The field did not take the focus, and without it some apps show a password they never got. Check that the app has it." }
  return reply
}
