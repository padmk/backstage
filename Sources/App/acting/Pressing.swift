// What a press does to an element: the action it offers, the selection of a list row, or a click at its middle.

import AppKit
import ApplicationServices
import HelperLink

private let pressActions = ["AXPress", "AXConfirm", "AXPick", "AXOpen"]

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

func press(_ asked: AXUIElement, app: AppIdentity, name: String?, foreground: Bool = false, session: AgentSession? = nil) throws -> JSON {
  if let session, let reply = try MenuBarItems.press(asked, app: app, name: name, foreground: foreground, session: session) { return reply }
  // Every element of a page offers a context menu, also plain text, whose press is a click.
  let isInPage = name == nil && pageEngine(of: asked) != nil
  let inside = isInPage ? pressableRow(around: asked) ?? innermostPress(filling: asked) : nil
  // A closed list holds its chosen option, whose press opens the list in some versions of Chromium and does nothing in others.
  if inside != nil { try requireNoMenuOpener(asked, reader: MenuReader(appName: app.name)) }
  var element = inside ?? asked
  var available = actions(of: element).map { offered in isInPage ? offered.filter { !isShowMenuAction($0) } : offered }
  // Qt takes a press of what is in a list and does nothing, while a click selects it.
  if name == nil, isQtElement(element), let parent = elementAttribute(element, kAXParentAttribute), stringAttribute(parent, kAXRoleAttribute) == kAXRowRole { available = [] }
  let clicked = isInPage && inside == nil && available != nil
    ? clickedPart(ofRow: element, takesPress: available?.contains(kAXPressAction) == true, app: app) : nil
  if let clicked {
    element = clicked
    try requireNoMenuOpener(element, reader: MenuReader(appName: app.name))
  } else if let action = try backgroundPressAction(element, name: name, available: available, reader: MenuReader(appName: app.name)) {
    let outcome = try performAXAction(element, action)
    return try pressReply(outcome, name.map { "performing \($0)" } ?? "pressing the element", ["delivery": "accessibility", "action": action])
  }
  // A list row, or the text in one, is selected the way a click would, since background clicks often miss
  // lists such as System Settings' privacy lists.
  if clicked == nil, let selectable = selectableSelfOrRow(element) {
    let outcome = try setAXAttribute(selectable, kAXSelectedAttribute, kCFBooleanTrue)
    guard outcome == .success else { throw axFailure(outcome, "selecting the element") }
    return ["delivery": "accessibility", "action": "select", "verified": boolAttribute(selectable, kAXSelectedAttribute) == true]
  }
  try scrollIntoPageView(element, app: app)
  guard let box = frame(of: element) else {
    throw HelperError(code: "action_failed", message: "The element has no action and no position.")
  }
  try requireShowing(element, app: app)
  let point = CGPoint(x: box.midX, y: box.midY), aim = Aim(element, at: point)
  try prepareInput(app: app, window: elementAttribute(element, kAXWindowAttribute), points: [point])
  try postCheckedClick(at: point, app: app, target: pointerTarget(for: element), count: 1, for: aim)
  return ["delivery": "pointer_event", "verified": false]
}

// Return right after text was put in a one-line field confirms that field, as it does for a person. Some apps, such as
// those built with SwiftUI, take the text without the focus and drop keys in the background, so Return would go nowhere or
// to whatever else has the focus. Nil where the key itself reaches the field, or where the field cannot be confirmed.
func confirmField(_ field: AXUIElement, app: AppIdentity) throws -> JSON? {
  guard !boolAttribute(field, kAXFocusedAttribute), stringAttribute(field, kAXRoleAttribute) == kAXTextFieldRole,
        actions(of: field)?.contains(kAXConfirmAction) == true else { return nil }
  // Somebody has gone on to another field since, and either could be meant.
  if let focus = focusedElement(of: app), textRoles.contains(stringAttribute(focus, kAXRoleAttribute) ?? "") {
    throw HelperError(code: "action_failed", message: "Another field has the focus than the one just written into, so Return was not sent. Sent again, it goes to the one with the focus.")
  }
  return try press(field, app: app, name: kAXConfirmAction)
}

private let keysBetweenQuestions = 16
private let letterToldSeconds = 0.3

// A page may move the focus on while text is typed, and the rest of it must not go into another field. Asked before every key; a
// page that nobody sees is made to tell what changed after the first one and then now and again, since that takes 40 ms.
func focusCheck(for element: AXUIElement, app: AppIdentity) -> () throws -> Void {
  guard pageEngine(of: element) != nil else {
    // An element that has gone tells no page either.
    guard stringAttribute(element, kAXRoleAttribute) == nil else { return {} }
    return { throw HelperError(code: "stale_element", message: "The field has gone, so nothing more was typed. Read the state before going on.") }
  }
  func value() -> String? { textAttribute(element, kAXValueAttribute) }
  var sent = 0, before: String?
  return {
    if sent == 0 {
      before = value()
      _ = waitAsking(around: element, app: app, seconds: focusToldSeconds) { boolAttribute(element, kAXFocusedAttribute) }
    } else if sent == 1 {
      // What the page does about a letter it tells together with the letter.
      _ = waitAsking(around: element, app: app, seconds: letterToldSeconds) { value() != before }
    } else if sent % keysBetweenQuestions == 1 {
      askForChanges(around: element, app: app)
    }
    sent += 1
    guard boolAttribute(element, kAXFocusedAttribute) else {
      throw HelperError(code: "action_failed", message: "The page moved the focus to another field. Read the state; type_text without a field goes on where the focus is now.")
    }
  }
}

// Text for no field in particular may go on in the next one, as a code with a field for each digit does. A password may not.
func secretCheck(for element: AXUIElement?, app: AppIdentity) -> () throws -> Void {
  guard let element, isSecureField(element) else { return {} }
  return focusCheck(for: element, app: app)
}

let focusToldSeconds = 0.4

// Keys go to the app's main window. Becoming that raises a window right below those of the app in front, which must show the
// user nothing new. One in the Dock would come out of it.
func makeMain(_ window: AXUIElement?, app: AppIdentity) throws -> Bool {
  guard let window, !appIsActive(app), !boolAttribute(window, kAXMainAttribute), !boolAttribute(window, kAXMinimizedAttribute), let number = windowNumber(of: window),
        WindowOrder.now().showsTheSame(raising: number, front: onMain { NSWorkspace.shared.frontmostApplication?.processIdentifier }) else { return false }
  return try setAXAttribute(window, kAXMainAttribute, kCFBooleanTrue) == .success
}

private let keysElsewhere = "Another window of the app has the keys, and this one would come over the user's windows to get them. Click the field first."

// Keys go wherever the app's focus is, so they are sent only once it is on this element.
func focusForKeys(_ element: AXUIElement, app: AppIdentity) throws {
  try prepareInput(app: app, window: elementAttribute(element, kAXWindowAttribute))
  func takesFocus() throws -> Bool {
    try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue)
    sleep(seconds: 0.05)
    return waitAsking(around: element, app: app, seconds: focusToldSeconds) { deadline in focusedElement(of: app, until: deadline).map { CFEqual($0, element) } == true }
  }
  // Another window of the app has its keys, maybe one on another Space.
  guard try takesFocus() || makeMain(elementAttribute(element, kAXWindowAttribute), app: app) && takesFocus() else {
    var message = "Could not focus this element, so nothing was typed."
    if elementAttribute(element, kAXWindowAttribute).map({ boolAttribute($0, kAXMinimizedAttribute) }) == true {
      message += " Its window is in the Dock, where it takes no keys. Bring it back with set_window, minimized: false and foreground: true, if the user agrees."
    } else if NSRunningApplication(processIdentifier: app.pid)?.isHidden == true {
      message += " The app is hidden, where it takes no keys. Show it behind the user's windows with set_window, state: shown."
    } else if elementAttribute(element, kAXWindowAttribute).map({ boolAttribute($0, kAXMainAttribute) }) == false {
      message += " " + keysElsewhere
    }
    throw HelperError(code: "action_failed", message: message)
  }
}
