// Reading a window and acting on it: presses, values, keys, scrolls, clicks and drags, each followed by a report
// of what changed.

import AppKit
import ApplicationServices
import HelperLink

private let pressActions = ["AXPress", "AXConfirm", "AXPick", "AXOpen"]
private let singleLineRoles: Set<String> = [kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"]
private func isSecureField(_ element: AXUIElement) -> Bool {
  isSecureField(role: stringAttribute(element, kAXRoleAttribute), subrole: readAttribute(element, kAXSubroleAttribute))
}
private let valueWatchChecks = 10
private let valueWatchInterval = 0.05
private let steadyValueChecks = 4

func applicationElement(_ app: AppIdentity) throws -> AXUIElement {
  try requireAccessibility(for: app)
  let element = AXUIElementCreateApplication(app.pid)
  prepareAccessibility(of: element, pid: app.pid)
  return element
}

func selectWindow(_ application: AXUIElement, params: JSON) throws -> AXUIElement {
  let all = windows(of: application)
  guard !all.isEmpty else {
    try requireNotTurnedAway(readAttribute(application, kAXWindowsAttribute), isTrusted: AXIsProcessTrusted())
    throw HelperError(code: "window_not_found", message: "The app has no window on this Space. It may be on another Space or in full screen (list_windows shows it), or closed: press with menu \"File > New…\" or launch_app with files opens one.")
  }
  let titles = all.map { stringAttribute($0, kAXTitleAttribute) ?? "" }
  guard let index = try windowIndex(params["window"], titles: titles) else {
    throw HelperError(code: "window_not_found", message: "There is no window \(params["window"] ?? ""). The app's windows: \(windowTitles(of: application, selected: nil)).")
  }
  return all[index]
}

// A window by its number, or by its title: the whole of it, or else a part only one window has. The front one when
// none is asked for, nil when there is no such window.
func windowIndex(_ wanted: Any?, titles: [String]) throws -> Int? {
  guard let title = wanted as? String else {
    // Only no window at all means the front one; anything else that is no number of a window finds none.
    let index = wanted == nil ? 0 : wanted as? Int ?? -1
    return titles.indices.contains(index) ? index : nil
  }
  let name = plain(title)
  let exact = titles.indices.filter { plain(titles[$0]) == name }
  let fitting = exact.isEmpty ? titles.indices.filter { plain(titles[$0]).contains(name) } : exact
  guard fitting.count < 2 else {
    throw HelperError(code: "ambiguous", message: "\(fitting.count) windows fit \"\(title)\": \(fitting.map { "\($0):\"\(titles[$0])\"" }.joined(separator: " ")). Give the number.")
  }
  return fitting.first
}

// The app's windows by number and title, with a star at `selected`.
func windowTitles(of application: AXUIElement, selected: AXUIElement?) -> String {
  titleList(windows(of: application), selected: selected)
}

// The same, or nil when the app did not say which windows it has.
func shownWindows(of application: AXUIElement) -> String? {
  guard !isScreenLocked(), let list = windowList(of: application) else { return nil }
  for window in list {
    // A title the app fails to give would read as a window that lost it.
    if case .unreadable = readAttribute(window, kAXTitleAttribute) { return nil }
  }
  return titleList(list, selected: nil)
}

private func titleList(_ windows: [AXUIElement], selected: AXUIElement?) -> String {
  let titles = windows.enumerated().map { index, window -> String in
    let isSelected = selected.map { CFEqual($0, window) } ?? false
    let sheet = hasModal(window) ? "+sheet" : ""
    return "\(index)\(isSelected ? "*" : ""):\"\(clamped(stringAttribute(window, kAXTitleAttribute) ?? ""))\"\(sheet)"
  }
  return "[\(titles.joined(separator: " "))]"
}

private func header(app: AppIdentity, application: AXUIElement, selected: AXUIElement?) -> String {
  // While the screen is locked only the window server knows the windows; they are numbered as screenshot takes them.
  if isScreenLocked() { return lockedHeader(app: app) }
  return "app=\"\(app.name)\" windows=\(windowTitles(of: application, selected: selected))"
}

struct WindowRead {
  // Empty for a read that asked to leave it out.
  let header: String
  let tree: RenderedTree
  // The element the read started from, which tells whether a later read is of the same place.
  let root: AXUIElement?
}

// `includeHeader` false leaves out the line about the app's windows, for repeated reads that only compare trees.
func readTree(app: AppIdentity, params: JSON, session: AgentSession, shownToAgent: Bool,
              seconds: TimeInterval = treeDeadlineSeconds, includeHeader: Bool = true) throws -> WindowRead {
  let application = try applicationElement(app)
  let maxElements = min(max(params["max_elements"] as? Int ?? defaultMaxElements, 1), 5000)
  var roots: [AXUIElement]
  var selected: AXUIElement?
  if let number = params["root"] as? Int {
    roots = [try session.table.element(number, pid: app.pid)]
  } else if params["menu_bar"] as? Bool == true {
    // An app without a menu bar answers with nothing, never with a window the agent did not ask for.
    let menuBar = readAttribute(application, kAXMenuBarAttribute)
    switch menuBar {
    case .value(let value):
      guard let menu = cfCast(value, to: AXUIElement.self, typeID: AXUIElementGetTypeID()) else {
        throw HelperError(code: "window_not_found", message: "\(app.name) shows no menu bar.")
      }
      roots = [menu]
    case .absent:
      throw HelperError(code: "window_not_found", message: "\(app.name) shows no menu bar.")
    case .unreadable(let error):
      try requireNotTurnedAway(menuBar, isTrusted: AXIsProcessTrusted())
      throw error == .cannotComplete
        ? HelperError(code: "timeout", message: "\(app.name) did not answer while its menu bar was read. Try again.")
        : HelperError(code: "action_failed", message: "\(app.name)'s menu bar could not be read (AX error \(error.rawValue)).")
    }
  } else if params["menu_extras"] as? Bool == true {
    // The app's own items on the right of the menu bar, such as status icons.
    guard let extras = elementAttribute(application, "AXExtrasMenuBar") else {
      throw HelperError(code: "window_not_found", message: "\(app.name) has no items in the menu bar. System items such as Wi-Fi and Sound belong to Control Center.")
    }
    roots = [extras]
  } else {
    selected = try selectWindow(application, params: params)
    roots = [selected!] + openMenus(of: application)
  }
  let mintedFrom = session.table.nextFreeNumber
  var tree = renderTree(roots: roots, pid: app.pid, table: session.table, maxElements: maxElements, shownToAgent: shownToAgent, seconds: seconds)
  if let last = session.lock.withLock({ session.lastReads[app.pid] }), !last.isPartial, last.covers(params, root: roots.first) {
    carryNumbers(&tree, previous: last.lines, mintedFrom: mintedFrom, table: session.table, pid: app.pid)
  }
  return WindowRead(header: includeHeader ? header(app: app, application: application, selected: selected) : "", tree: tree, root: roots.first)
}

// An app can bring itself forward in response to an action, for example when it shows or closes a dialog.
// The user was working in another app, so that app gets the focus back. Returns whether it had to.
func returnFocus(to previous: NSRunningApplication?, from pid: pid_t) -> Bool {
  // A refusal before dispatch cannot have brought the app forward. The user may have switched to it.
  guard currentConnection()?.effectBegan != false, let previous, previous.processIdentifier != pid, !previous.isTerminated,
    onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == pid
  else { return false }
  return bringForward(previous)
}

// The requests that act on an app, alone or as steps of run_actions.
let actionMethods = Set(actionToolNames)

// An action with its targets found: what was given by name is an element now, or a point where the picture says it.
struct PreparedAction {
  let tool: String
  let params: JSON
  // The lines of the elements found by name, for the reply.
  var matched: [String] = []
  var baseline: LastRead?
  // Where the text was recognized, for a target the window shows only as a picture.
  var pictured: PicturedWindow?
}

// A target that says nothing must not turn into typing or clicking wherever the focus is.
func requireSaidTarget(_ params: JSON, prefix: String) throws {
  guard params["\(prefix)element"] == nil, TargetQuery(params, prefix: prefix) == nil else { return }
  if ["name", "role", "near"].contains(where: { params["\(prefix)\($0)"] != nil }) {
    throw HelperError(code: "invalid_request", message: "\(prefix)name is empty. Give the control's name or role, or leave all of them out.")
  }
}

// Finding a target by name can take up to 30 s, in which the user may exclude the app, start working in it or lock the
// screen, and the app may quit, so all of that is checked again before the action.
func prepareAction(_ tool: String, app: AppIdentity, params: JSON, session: AgentSession) throws -> PreparedAction {
  session.table.beginStep()
  // An end of a drag given by its number is checked before the other is looked for by name, which may find the same number.
  for key in ["from_element", "to_element"] {
    if let number = params[key] as? Int { _ = try session.table.element(number, pid: app.pid) }
  }
  let prepared = try findTargets(tool, app: app, params: params, session: session)
  guard !prepared.matched.isEmpty else { return prepared }
  if let connection = currentConnection(), tool != "read_text" { try waitForUser(in: app, connection: connection) }
  try requireStillUsable(app, for: prepared, session: session)
  return prepared
}

func requireStillUsable(_ app: AppIdentity, for prepared: PreparedAction, session: AgentSession) throws {
  try AccessGate.require(app, session: session)
  try requireSameProcess(app)
  try requireScreenUnlocked(prepared.tool, params: prepared.params, app: app, session: session)
}

private func findTargets(_ tool: String, app: AppIdentity, params: JSON, session: AgentSession) throws -> PreparedAction {
  var prepared = PreparedAction(tool: tool, params: params)
  guard params["menu"] == nil, params["shortcut"] == nil else { return prepared }
  var filled = params
  var found: [String] = []
  for prefix in tool == "drag" ? ["from_", "to_"] : [""] where params["\(prefix)element"] == nil {
    guard let query = TargetQuery(params, prefix: prefix) else {
      try requireSaidTarget(params, prefix: prefix)
      continue
    }
    let search = try findTarget(query, tool: tool, app: app, params: params, session: session)
    prepared.baseline = prepared.baseline ?? search.baseline
    switch search.found {
    case .element(let number, let line):
      filled["\(prefix)element"] = number
      found.append(line + (search.otherWindow.map { " in the window \"\(clamped($0))\", which is not in front" } ?? ""))
    case .text(let line, let window):
      guard ["press", "click_at", "drag"].contains(tool) else {
        throw HelperError(code: "not_found", message: "\(query.text) shows only in the window's picture, not as an element \(tool) could use.")
      }
      filled["\(prefix)x"] = Double(line.frame.midX)
      filled["\(prefix)y"] = Double(line.frame.midY)
      if let other = prepared.pictured, !CFEqual(other.element, window.element) {
        throw HelperError(code: "invalid_request", message: "Both ends must be in the same window.")
      }
      prepared.pictured = window
      // For the report of the change; the click itself goes to the window of the picture.
      filled["window"] = windows(of: AXUIElementCreateApplication(app.pid)).firstIndex { CFEqual($0, window.element) }
      if tool == "press" {
        return PreparedAction(tool: "click_at", params: filled, matched: ["the text \"\(line.text)\" in the window's picture"], baseline: prepared.baseline, pictured: window)
      }
      found.append("the text \"\(line.text)\" in the window's picture")
    }
  }
  return PreparedAction(tool: tool, params: filled, matched: found, baseline: prepared.baseline, pictured: prepared.pictured)
}

// Runs one action without reporting its effect, which the caller does once for one action or a plan.
func performAction(_ prepared: PreparedAction, app: AppIdentity, session: AgentSession) throws -> JSON {
  // Reading the state before the action takes time too.
  try requireStillUsable(app, for: prepared, session: session)
  try requireUserNotWorking(in: app)
  try requireScreenStillFree(prepared.params, session: session)
  try prepared.pictured?.requireUnchanged()
  var reply = try perform(prepared, app: app, session: session)
  if !prepared.matched.isEmpty { reply["matched"] = prepared.matched.joined(separator: " → ") }
  return reply
}

private func perform(_ prepared: PreparedAction, app: AppIdentity, session: AgentSession) throws -> JSON {
  let (method, params) = (prepared.tool, prepared.params)
  // Reading a long menu bar takes seconds, in which the user may start working in the app.
  let check = {
    try requireStillUsable(app, for: prepared, session: session)
    try requireUserNotWorking(in: app)
  }
  if method == "press" {
    if params["menu"] != nil || params["shortcut"] != nil { return try runMenuCommand(app: app, params: params, beforeRunning: check) }
    guard params["element"] != nil else { throw HelperError(code: "invalid_request", message: "Give element, name, menu or shortcut.") }
    let element = try session.table.element(integer(params, "element"), pid: app.pid)
    return try press(element, app: app, name: params["action"] as? String)
  }
  // Each element is looked up once, so every part of the action uses the same one.
  var elements = ActionElements(app: app, session: session, window: prepared.pictured?.element)
  for key in ["element", "from_element", "to_element"] {
    if let number = params[key] as? Int { elements.resolved[key] = try session.table.element(number, pid: app.pid) }
  }
  switch method {
  case "set_value": return try setValue(app: app, params: params, session: session, elements: elements)
  case "type_text": return try typeText(app: app, params: params, session: session, elements: elements)
  case "select_text": return try selectText(app: app, params: params, session: session, elements: elements)
  case "press_key":
    let key = try KeyCombination.parse(try string(params, "key"))
    // In the background most apps drop a shortcut sent as keys, while its command in the menus works.
    if let ran = try runShortcut(key, app: app, beforeRunning: check) { return ran }
    try requireNoMenuKey(key, app: app)
    try prepareInput(app: app, window: nil)
    try postKey(key, app: app)
    return ["delivery": "key_events", "verified": false]
  case "scroll": return try scroll(app: app, params: params, session: session, elements: elements)
  case "drag": return try drag(app: app, params: params, session: session, elements: elements)
  case "click_at": return try clickAt(app: app, params: params, session: session, elements: elements)
  default: throw HelperError(code: "unknown_method", message: "Unknown action \(method).")
  }
}

// The elements an action names, by argument, as performAction already looked them up; any other is looked up now.
struct ActionElements {
  let app: AppIdentity
  let session: AgentSession
  // The window points are in, where it is known better than by its number or title.
  var window: AXUIElement?
  var resolved: [String: AXUIElement] = [:]

  func element(_ params: JSON, _ key: String = "element") throws -> AXUIElement {
    if let element = resolved[key] { return element }
    return try session.table.element(integer(params, key), pid: app.pid)
  }
}

func isShowMenuAction(_ name: String) -> Bool { name == "ShowMenu" || name == kAXShowMenuAction }

// A nil action permits selection or a click. A refused press must never fall through to either.
func backgroundPressAction(_ element: AXUIElement, name: String?, available: [String]?, reader: MenuReader) throws -> String? {
  // Standard actions may be named without their AX prefix, and an app's own ones as the state shows them.
  let action = name.map { name in
    if available?.contains(name) == true || name.hasPrefix("AX") { return name }
    return available?.first { shownAction($0) == name } ?? "AX\(name)"
  }
  if action != kAXCancelAction { try requireNoMenuOpener(element, reader: reader) }
  if let action, isShowMenuAction(action) { throw menuRequiresUser }
  guard let available else {
    throw HelperError(code: "action_failed", message: "The element's actions could not be read, so nothing was pressed. Read the state again.")
  }
  if let action, let name {
    guard available.contains(action) else {
      let offered = available.filter { !isShowMenuAction($0) }
      throw HelperError(code: "action_failed", message: "The element does not offer \(name). It offers: \(offered.map(shownAction).joined(separator: ", ")).")
    }
    return action
  }
  if let action = pressActions.first(where: available.contains) { return action }
  // A track header offered only ShowMenu. A default press must not turn it into a click.
  if available.contains(where: isShowMenuAction) { throw menuRequiresUser }
  return nil
}

private func press(_ element: AXUIElement, app: AppIdentity, name: String?) throws -> JSON {
  if let action = try backgroundPressAction(element, name: name, available: actions(of: element), reader: MenuReader(appName: app.name)) {
    let outcome = try performAXAction(element, action)
    return try pressReply(outcome, name.map { "performing \($0)" } ?? "pressing the element", ["delivery": "accessibility", "action": action])
  }
  // A list row, or the text in one, is selected the way a click would, since background clicks often miss
  // lists such as System Settings' privacy lists.
  if let selectable = selectableSelfOrRow(element) {
    let outcome = try setAXAttribute(selectable, kAXSelectedAttribute, kCFBooleanTrue)
    guard outcome == .success else { throw axFailure(outcome, "selecting the element") }
    return ["delivery": "accessibility", "action": "select", "verified": boolAttribute(selectable, kAXSelectedAttribute) == true]
  }
  guard let box = frame(of: element) else {
    throw HelperError(code: "action_failed", message: "The element has no action and no position.")
  }
  let point = CGPoint(x: box.midX, y: box.midY)
  try prepareInput(app: app, window: elementAttribute(element, kAXWindowAttribute), points: [point])
  try postCheckedClick(at: point, app: app, target: pointerTarget(for: element), count: 1)
  return ["delivery": "pointer_event", "verified": false]
}

private let rowSearchDepth = 4

// The element when it can be selected, else the row it sits in when that can.
private func selectableSelfOrRow(_ element: AXUIElement) -> AXUIElement? {
  if isSettable(element, kAXSelectedAttribute) { return element }
  var current = element
  for _ in 0..<rowSearchDepth {
    guard let parent = elementAttribute(current, kAXParentAttribute) else { return nil }
    if stringAttribute(parent, kAXRoleAttribute) == kAXRowRole { return isSettable(parent, kAXSelectedAttribute) ? parent : nil }
    current = parent
  }
  return nil
}

func setValue(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let element = try elements.element(params)
  let text = try string(params, "value")
  let foreground = params["foreground"] as? Bool == true
  let writable = isSettable(element, kAXValueAttribute)
  if foreground || (!writable && stringAttribute(element, kAXRoleAttribute) == kAXPopUpButtonRole) {
    let select = { try selectPopUpValue(text, control: element, app: app, session: session, foreground: foreground) }
    return try foreground ? UsersView.whileForward(select) : select()
  }
  guard writable else {
    throw HelperError(code: "not_settable", message: "This element's value cannot be set. Try type_text.")
  }
  let before = attribute(element, kAXValueAttribute)
  if let typed = try replaceThroughFieldEditor(element, with: text, before: before) { return typed }
  let value: CFTypeRef
  if before is NSNumber {
    guard let parsed = Double(text), parsed.isFinite else {
      throw HelperError(code: "invalid_request", message: "This element takes a number, not \(text).")
    }
    value = NSNumber(value: parsed)
  } else {
    value = text as NSString
  }
  let outcome = try setAXAttribute(element, kAXValueAttribute, value)
  guard outcome == .success else { throw axFailure(outcome, "setting the value") }
  // A secure field cannot be read back.
  if isSecureField(element) { return ["delivery": "accessibility", "verified": false] }
  if sameValue(before, value), sameValue(attribute(element, kAXValueAttribute), value) { return ["delivery": "unchanged", "verified": true] }
  switch watchValue(of: element, from: before, until: value) {
  case .reached:
    return ["delivery": "accessibility", "verified": true]
  case .unchanged:
    throw HelperError(code: "outcome_unknown", message: "The app accepted the value, but the element still shows the old one. Read the state before trying again.")
  case .unreadable:
    return ["delivery": "accessibility", "verified": false]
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
  if !boolAttribute(element, kAXFocusedAttribute) {
    try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue)
    sleep(seconds: 0.05)
  }
  guard boolAttribute(element, kAXFocusedAttribute), isSettable(element, kAXSelectedTextRangeAttribute),
    isSettable(element, kAXSelectedTextAttribute) else { return nil }
  var everything = CFRange(location: 0, length: (current as NSString).length)
  guard let range = AXValueCreate(.cfRange, &everything),
    try setAXAttribute(element, kAXSelectedTextRangeAttribute, range) == .success else { return nil }
  if current == text, attribute(element, kAXValueAttribute) as? String == text { return ["delivery": "unchanged", "verified": true] }
  let outcome = try setAXAttribute(element, kAXSelectedTextAttribute, text as NSString)
  guard outcome == .success else { throw axFailure(outcome, "setting the value") }
  switch watchValue(of: element, from: current as NSString, until: text as NSString) {
  case .reached:
    return ["delivery": "accessibility", "verified": true]
  case .unreadable:
    return ["delivery": "accessibility", "verified": false]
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

private enum ValueWatch {
  case reached, changed, unchanged, unreadable
}

// Apps may apply a change a moment after accepting it. Stops early once the value differs from `before`,
// or, when a target is given, once it matches the target.
private func watchValue(of element: AXUIElement, from before: AnyObject?, until target: AnyObject? = nil) -> ValueWatch {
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
    sleep(seconds: valueWatchInterval)
  }
  return outcome
}

func requireTextForKeys(_ text: String) throws {
  // Return may submit a form and Tab moves the focus, so these never go out as a side effect of text.
  if text.contains(where: { $0.isNewline || $0 == "\t" }) {
    throw HelperError(code: "invalid_request", message: "This route sends keys, so line breaks and tabs are refused. Use press_key for them.")
  }
}

private func requireFocus(in window: AXUIElement, app: AppIdentity) throws {
  let focused = elementAttribute(AXUIElementCreateApplication(app.pid), kAXFocusedUIElementAttribute)
  let own = focused.flatMap { stringAttribute($0, kAXRoleAttribute) == kAXWindowRole ? $0 : elementAttribute($0, kAXWindowAttribute) }
  guard let own, CFEqual(own, window) else {
    throw HelperError(code: "action_failed", message: "The app's focus is not in that window, so nothing was typed. Give the field by name or element.")
  }
}

// Once text may have arrived, no later route runs, so nothing is inserted twice.
func typeText(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let text = try nonEmptyString(params, "text")
  guard let number = params["element"] as? Int else {
    try requireTextForKeys(text)
    // Keys go wherever the app's focus is, which must be in the window asked for.
    if params["window"] != nil { try requireFocus(in: selectWindow(applicationElement(app), params: params), app: app) }
    try prepareInput(app: app, window: nil)
    try postCheckedText(text, app: app)
    return ["delivery": "key_events", "verified": false]
  }
  let element = try elements.resolved["element"] ?? session.table.element(number, pid: app.pid)
  let isSecure = isSecureField(element)
  let isSingleLine = isSecure || singleLineRoles.contains(stringAttribute(element, kAXRoleAttribute) ?? "")
  if isSingleLine, text.contains(where: \.isNewline) {
    throw HelperError(code: "invalid_request", message: "This field holds one line. Use press_key with return to submit it.")
  }

  let before = isSecure ? nil : textAttribute(element, kAXValueAttribute)
  // The app said it took the text, which does not show yet.
  var mayHaveArrived = false
  if let before {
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
      let selectedBefore = textAttribute(element, kAXSelectedTextAttribute)
      let outcome = try setAXAttribute(element, kAXSelectedTextAttribute, text as NSString)
      if outcome == .cannotComplete { throw axFailure(outcome, "inserting the text") }
      if outcome == .success {
        // Replacing a selection with the same text leaves the value as it was.
        if selectedBefore == text { return ["delivery": "accessibility", "verified": false] }
        switch watchValue(of: element, from: before as NSString) {
        case .changed, .reached:
          return ["delivery": "accessibility", "verified": true]
        case .unreadable:
          return ["delivery": "accessibility", "verified": false]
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
        switch watchValue(of: element, from: before as NSString, until: appended as NSString) {
        case .reached:
          return ["delivery": "value_appended_at_end", "verified": true]
        case .changed, .unreadable:
          return ["delivery": "value_appended_at_end", "verified": false]
        case .unchanged:
          throw HelperError(code: "outcome_unknown", message: "The app accepted the text, but the field still shows the old value. Read the state before trying again.")
        }
      }
    }
  }

  guard !mayHaveArrived else {
    throw HelperError(code: "outcome_unknown", message: "The app accepted the text, but the field still shows the old value. Read the state before trying again.")
  }
  // Keys go wherever the app's focus is, so they are sent only once it is on this element.
  try requireTextForKeys(text)
  try prepareInput(app: app, window: elementAttribute(element, kAXWindowAttribute))
  try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue)
  sleep(seconds: 0.05)
  let focused = attribute(AXUIElementCreateApplication(app.pid), kAXFocusedUIElementAttribute)
  guard let focused, CFEqual(focused, element) else {
    throw HelperError(code: "action_failed", message: "Could not focus this element, so nothing was typed.")
  }
  try postCheckedText(text, app: app)
  guard let before else { return ["delivery": "key_events", "verified": false] }
  if case .changed = watchValue(of: element, from: before as NSString) { return ["delivery": "key_events", "verified": true] }
  return ["delivery": "key_events", "verified": false]
}

func scroll(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let direction = try string(params, "direction")
  let pages = min(max(params["pages"] as? Int ?? 1, 1), 20)
  guard ["up", "down", "left", "right"].contains(direction) else {
    throw HelperError(code: "invalid_request", message: "direction must be up, down, left or right.")
  }
  let element = try elements.element(params)
  let vertical = direction == "up" || direction == "down"
  let forward = direction == "down" || direction == "right"

  let barName = vertical ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute
  // The first area up from the element with a scroll bar that can be set, with the bar and where it stands.
  var found: (area: AXUIElement, bar: AXUIElement, position: Double)?
  _ = selfOrAncestor(of: element) { area in
    guard let bar = elementAttribute(area, barName), let position = attribute(bar, kAXValueAttribute) as? Double,
      isSettable(bar, kAXValueAttribute) else { return false }
    found = (area, bar, position)
    return true
  }
  if let found, let step = pageStep(area: found.area, bar: found.bar, vertical: vertical) {
    let next = scrollPosition(from: found.position, step: step, pages: forward ? pages : -pages)
    let outcome = try setAXAttribute(found.bar, kAXValueAttribute, NSNumber(value: next))
    guard outcome == .success else { throw axFailure(outcome, "scrolling") }
    return scrollBarReport(from: found.position, wanted: next, now: attribute(found.bar, kAXValueAttribute) as? Double)
  }
  // A list without a scroll bar may still move by its own page actions, as WhatsApp's chat does, which needs no
  // pointer event. A scroll bar comes first: a standard scroll view lists these actions and refuses them.
  let pageAction = vertical ? (forward ? "AXScrollDownByPage" : "AXScrollUpByPage") : (forward ? "AXScrollRightByPage" : "AXScrollLeftByPage")
  if let area = selfOrAncestor(of: element, where: { actions(of: $0)?.contains(pageAction) == true }) {
    try scrollByPages(pages) { try performAXAction(area, pageAction) }
    // The app accepted each page; whether the content moved shows only in what it reads back.
    return ["delivery": "accessibility", "action": pageAction, "verified": false]
  }
  guard vertical, let box = frame(of: element) else {
    throw HelperError(code: "action_failed", message: "No scroll bar or scroll action was found for this element.")
  }
  try requireShown(app)
  try postScroll(at: CGPoint(x: box.midX, y: box.midY), target: pointerTarget(for: element), app: app, lines: Int32((forward ? -10 : 10) * pages))
  return ["delivery": "pointer_event", "verified": false]
}

private func selfOrAncestor(of element: AXUIElement, where matches: (AXUIElement) -> Bool) -> AXUIElement? {
  var current: AXUIElement? = element
  for _ in 0..<12 {
    guard let candidate = current else { return nil }
    if matches(candidate) { return candidate }
    current = elementAttribute(candidate, kAXParentAttribute)
  }
  return nil
}

// A scroll bar's value runs from 0 to 1 over the distance the content can move, which is its length less the
// visible part, so one page is the visible length over that distance.
func scrollBarPageStep(visible: Double, content: Double) -> Double? {
  guard visible > 0, content > visible else { return nil }
  return visible / (content - visible)
}

// A scroll bar's value read back after it was set. A bar already at its end in that direction did not move, and a
// value that cannot be read back or did not take is not confirmed.
func scrollBarReport(from position: Double, wanted: Double, now: Double?) -> JSON {
  if wanted == position {
    return ["delivery": "accessibility", "verified": false, "note": "The area is already at its end in that direction, so nothing moved."]
  }
  let verified = now.map { value in
    let moved = wanted > position ? value > position : value < position
    return moved && abs(value - wanted) < 0.001
  } ?? false
  return ["delivery": "accessibility", "verified": verified]
}

// One page action after another. Pages that went through stay scrolled, so a refusal after the first leaves the
// position between where it was and where it was asked to go.
func scrollByPages(_ pages: Int, page: () throws -> AXError) throws {
  for done in 0..<pages {
    let outcome = try page()
    guard outcome == .success else {
      guard done > 0 else { throw axFailure(outcome, "scrolling") }
      throw HelperError(code: "outcome_unknown", message: "The area scrolled \(done) of \(pages) pages, then the app refused the next (AX error \(outcome.rawValue)). Read the state before scrolling again.")
    }
  }
}

func scrollPosition(from position: Double, step: Double, pages: Int) -> Double {
  min(max(position + step * Double(pages), 0), 1)
}

// One page as a step of the bar's value, from the lengths of the area and its content, or else of the knob and
// the bar, since the knob's share of the bar is the visible share of the content. Nil when neither can be read.
private func pageStep(area: AXUIElement, bar: AXUIElement, vertical: Bool) -> Double? {
  let length = { (box: CGRect) in Double(vertical ? box.height : box.width) }
  if let visible = frame(of: area), let content = ((attribute(area, kAXContentsAttribute) as? [AXUIElement]) ?? []).first.flatMap(frame(of:)),
    let step = scrollBarPageStep(visible: length(visible), content: length(content)) {
    return step
  }
  let knob = ((attribute(bar, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
    .first { stringAttribute($0, kAXRoleAttribute) == kAXValueIndicatorRole }
  guard let knob, let knobBox = frame(of: knob), let barBox = frame(of: bar) else { return nil }
  return scrollBarPageStep(visible: length(knobBox), content: length(barBox))
}

// Chromium ignores input to a window that is not key, so its window is made key inside the app first. An app
// the user is working in already has its key window.
func prepareInput(app: AppIdentity, window: AXUIElement?, points: [CGPoint] = []) throws {
  if !points.isEmpty { try requireShown(app) }
  guard isChromiumApp(path: app.path),
        onMain({ NSRunningApplication(processIdentifier: app.pid)?.isActive }) == false else { return }
  let application = AXUIElementCreateApplication(app.pid)
  let target = window ?? elementAttribute(application, kAXMainWindowAttribute) ?? windows(of: application).first
  guard let target, let number = windowNumber(of: target) else { return }
  // Check before changing the key window, then check the hit again at dispatch.
  for point in points { try requireNoMenuOpener(at: point, app: app, target: pointerTarget(for: target)) }
  _ = try makeKeyInApp(window: number, app: app, try beginEffect())
}

// The window a click on an element goes to: its own, which the element is or is in. A click through the system needs
// it, since it checks that this window is on top at the point, and another window of the app could be there; a
// background click falls back to the chosen window (nil), which only places its events.
func clickWindow<Window>(own: Window?, foreground: Bool) throws -> Window? {
  guard let own else {
    guard !foreground else {
      throw HelperError(code: "action_failed", message: "The element's window cannot be read, so it is unknown which window a click through the system would reach; nothing was clicked. Click without foreground, or at x and y in the window.")
    }
    return nil
  }
  return own
}

// Only use an uncounted press for a plain coordinate click in a window exposing just its frame.
// A control may depend on clickCount == 1, so keep ordinary clicks on any uncertainty.
func useUncountedClick(style: ClickStyle, count: Int, atCoordinates: Bool, inactive: Bool, frameOnly: () -> Bool) -> Bool {
  atCoordinates && count == 1 && style.button == .left && style.flags.isEmpty && inactive && frameOnly()
}

func isFrameChild(subrole: String?, role: String?, title: String?, value: String?) -> Bool {
  if ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(subrole) { return true }
  return role == kAXStaticTextRole && title != nil && value == title
}

private func exposesOnlyFrame(_ window: AXUIElement) -> Bool {
  // Bound the extra reads even if a large window lists all its controls directly.
  guard let children = attribute(window, kAXChildrenAttribute) as? [AnyObject], children.count <= 8 else { return false }
  let title = stringAttribute(window, kAXTitleAttribute)
  return children.allSatisfy { value in
    guard let child = cfCast(value, to: AXUIElement.self, typeID: AXUIElementGetTypeID()) else { return false }
    let role = stringAttribute(child, kAXRoleAttribute)
    return isFrameChild(subrole: stringAttribute(child, kAXSubroleAttribute), role: role, title: title,
                        value: role == kAXStaticTextRole ? stringAttribute(child, kAXValueAttribute) : nil)
  }
}

// A click at a point in window coordinates, or at an element's center.
func clickAt(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let application = try applicationElement(app)
  var style = try ClickStyle.parse(button: params["button"] as? String, modifiers: params["modifiers"] as? [String] ?? [],
                                   foreground: params["foreground"] as? Bool == true)
  let window: AXUIElement
  let point: CGPoint
  if params["element"] is Int {
    let element = try elements.element(params)
    guard let box = frame(of: element) else { throw HelperError(code: "action_failed", message: "The element has no position.") }
    let own = stringAttribute(element, kAXRoleAttribute) == kAXWindowRole ? element : elementAttribute(element, kAXWindowAttribute)
    window = try clickWindow(own: own, foreground: params["foreground"] as? Bool == true) ?? selectWindow(application, params: params)
    point = CGPoint(x: box.midX, y: box.midY)
  } else {
    guard params["x"] != nil, params["y"] != nil else {
      throw HelperError(code: "invalid_request", message: "Give element, or x and y.")
    }
    let x = try number(params, "x")
    let y = try number(params, "y")
    window = try elements.window ?? selectWindow(application, params: params)
    guard let box = frame(of: window) else {
      throw HelperError(code: "action_failed", message: "The window has no position.")
    }
    guard x >= 0, y >= 0, x <= box.width, y <= box.height else {
      throw HelperError(code: "out_of_window", message: "The point is outside the window (\(wholePoints(box.width))×\(wholePoints(box.height))).")
    }
    point = CGPoint(x: box.minX + x, y: box.minY + y)
  }
  let count = params["count"] as? Int ?? 1
  if params["foreground"] as? Bool == true {
    try UsersView.whileForward { try postForegroundClick(at: point, window: window, app: app, count: count, style: style) }
    return ["delivery": "foreground_pointer_event", "verified": false, "window": stringAttribute(window, kAXTitleAttribute) ?? ""]
  }
  try prepareInput(app: app, window: window, points: [point])
  let target = try pointerTarget(for: window, pictured: elements.window != nil)
  if target.window != nil, point.y >= target.origin.y + 32, !isChromiumApp(path: app.path) {
    style.uncounted = useUncountedClick(style: style, count: count, atCoordinates: params["element"] == nil,
                                       inactive: onMain { NSRunningApplication(processIdentifier: app.pid)?.isActive } == false) {
      exposesOnlyFrame(window)
    }
  }
  try postCheckedClick(at: point, app: app, target: target, count: count, style: style)
  return ["delivery": "pointer_event", "verified": false, "window": stringAttribute(window, kAXTitleAttribute) ?? ""]
}

// Text found in a picture was found in one window, so the event needs that window's number.
private func pointerTarget(for window: AXUIElement, pictured: Bool) throws -> PointerTarget {
  let target = pointerTarget(for: window)
  guard !pictured || target.window != nil else {
    throw HelperError(code: "action_failed", message: "The window that shows the text could not be addressed, so nothing was clicked. Try click_at with x and y.")
  }
  return target
}

// Each end is an element's center or a point in window coordinates; the window is the element's, or the one chosen.
private func dragPoint(_ end: String, params: JSON, elements: ActionElements, window: AXUIElement) throws -> (point: CGPoint, window: AXUIElement) {
  if params["\(end)_element"] is Int {
    let element = try elements.element(params, "\(end)_element")
    guard let box = frame(of: element) else { throw HelperError(code: "action_failed", message: "The \(end) element has no position.") }
    let owner = elementAttribute(element, kAXWindowAttribute) ?? window
    return (CGPoint(x: box.midX, y: box.midY), owner)
  }
  guard let x = params["\(end)_x"] as? Double, let y = params["\(end)_y"] as? Double else {
    throw HelperError(code: "invalid_request", message: "Give \(end)_element, or \(end)_x and \(end)_y.")
  }
  guard let box = frame(of: window), x >= 0, y >= 0, x <= box.width, y <= box.height else {
    throw HelperError(code: "out_of_window", message: "The \(end) point is outside the window.")
  }
  return (CGPoint(x: box.minX + x, y: box.minY + y), window)
}

func drag(app: AppIdentity, params: JSON, session: AgentSession, elements: ActionElements) throws -> JSON {
  let window = try elements.window ?? selectWindow(try applicationElement(app), params: params)
  let start = try dragPoint("from", params: params, elements: elements, window: window)
  let end = try dragPoint("to", params: params, elements: elements, window: window)
  guard CFEqual(start.window, end.window) else {
    throw HelperError(code: "invalid_request", message: "Both ends must be in the same window.")
  }
  try prepareInput(app: app, window: start.window, points: [start.point, end.point])
  try postCheckedDrag(from: start.point, to: end.point, app: app, target: pointerTarget(for: start.window, pictured: elements.window != nil))
  return ["delivery": "pointer_event", "verified": false]
}
