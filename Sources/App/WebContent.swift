// Pages of Chromium, in browsers and Electron apps. Their elements answer like native ones but take input their own way:
// a text put in as a selection and a number set as a value are accepted and dropped (measured on Electron 44, macOS
// 27.3.1), so each kind of control gets the route that reaches the page, which then hears of it as of typing.

import AppKit
import ApplicationServices
import HelperLink
import Synchronization

enum PageEngine { case chromium, webKit }

// What draws the page the element is in; nil for one that is in none. Only Chromium gives its elements a number of its own.
func pageEngine(of element: AXUIElement) -> PageEngine? {
  if case .value = readAttribute(element, "ChromeAXNodeId") { return .chromium }
  if case .value = readAttribute(element, "AXDOMIdentifier") { return .webKit }
  return nil
}

// Chromium builds the tree of its pages only when asked, and some 2 s later (2.05 s on Electron 44, 2.1 s on Chrome for
// Testing), so whoever looks first waits for the page rather than taking an empty window for all there is.
private let askedProcesses = Mutex<[pid_t: ProcessStart?]>([:])
private let pageSeconds = 2.6
private let webKitSeconds = 0.6

func prepareAccessibility(of application: AXUIElement, app: AppIdentity) {
  let pid = app.pid
  ScreenReaderMode.noteUse(of: pid)
  // A pid passes to other apps, which were not asked yet.
  let wasAsked = askedProcesses.withLock { asked in
    defer { asked[pid] = app.processStart }
    return asked[pid] == .some(app.processStart)
  }
  guard !wasAsked else { return }
  // Not through the effect gate: it only lets the app be read, and reads precede every effect.
  let answer = AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
  // An app that is still starting cannot be asked yet, and one that was not asked never shows its pages.
  if answer == .cannotComplete || answer == .invalidUIElement { return forgetAsking(pid) }
  // WebKit starts on its tree when first asked, and has it 0.1 s later.
  if answer != .success, interfaces(path: app.path).contains(.webKit) { return waitForWebKit(in: application) }
  // Browsers do not know that one, which is Electron's own.
  guard answer == .success || (isChromiumApp(path: app.path) && ScreenReaderMode.turnOn(for: application, pid: pid)) else { return }
  let deadline = Date().addingTimeInterval(pageSeconds)
  while Date() < deadline, currentConnection()?.stopCause == nil {
    if let window = windows(of: application).first, hasPage(window, until: deadline) { return }
    sleep(seconds: 0.05)
  }
}

private func waitForWebKit(in application: AXUIElement) {
  let deadline = Date().addingTimeInterval(webKitSeconds)
  while let window = windows(of: application).first, holdsEmptyGroup(window, until: deadline), !hasPage(window, until: deadline), Date() < deadline, currentConnection()?.stopCause == nil { sleep(seconds: 0.03) }
}

// The view of a page that has not answered yet.
private func holdsEmptyGroup(_ window: AXUIElement, until deadline: Date) -> Bool {
  let connection = currentConnection()
  return (attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).contains { part in
    Date() < deadline && connection?.stopCause == nil && stringAttribute(part, kAXRoleAttribute) == kAXGroupRole && (attribute(part, kAXChildrenAttribute) as? [AXUIElement] ?? []).isEmpty
  }
}

private func forgetAsking(_ pid: pid_t) { askedProcesses.withLock { _ = $0.removeValue(forKey: pid) } }

// Browsers describe what they draw while a screen reader is there, which they tell by an attribute it sets.
// It makes them slower, so it is taken back once no agent has used the app for a while.
enum ScreenReaderMode {
  private static let attribute = "AXEnhancedUserInterface"
  private static let idleSeconds: TimeInterval = 600
  private static let checkSeconds: TimeInterval = 60
  // Meanwhile no other app can be asked for its page.
  private static let offSeconds: Float = 0.15
  private struct Use {
    var at = Date()
    // The process it was turned on in, since a pid can pass to another one.
    let start: ProcessStart?
  }

  // When each app it was turned on for was last used.
  private static let used = Mutex<[pid_t: Use]>([:])

  static func noteUse(of pid: pid_t) { used.withLock { $0[pid]?.at = Date() } }

  // Whether it is on now. One that was on already, for a screen reader, stays that one's.
  static func turnOn(for application: AXUIElement, pid: pid_t) -> Bool {
    switch readAttribute(application, attribute) {
    // One that does not say whether it is on is left alone.
    case .unreadable: return false
    case .value(let isOn) where (isOn as? NSNumber)?.boolValue == true: return true
    case .value, .absent: break
    }
    // The answer is an error (-25208) although it takes effect, so it counts as on from here, whatever the app says next.
    AXUIElementSetAttributeValue(application, attribute as CFString, kCFBooleanTrue)
    let isFirst = used.withLock { used in
      defer { used[pid] = Use(start: processStart(of: pid)) }
      return used.isEmpty
    }
    if isFirst { watch() }
    return boolAttribute(application, attribute)
  }

  // Goes on while any app is left in this state.
  private static func watch() {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + checkSeconds) {
      for pid in used.withLock({ Array($0.keys) }) { turnOff(pid, ifIdleFor: idleSeconds) }
      if used.withLock({ !$0.isEmpty }) { watch() }
    }
  }

  // All in one step, for which a use that comes meanwhile waits: it then asks anew, and does not lose the page halfway.
  private static func turnOff(_ pid: pid_t, ifIdleFor seconds: TimeInterval) {
    used.withLock { used in
      guard let use = used[pid], Date().timeIntervalSince(use.at) >= seconds else { return }
      used[pid] = nil
      if let start = use.start, processStart(of: pid) == start {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, offSeconds)
        AXUIElementSetAttributeValue(application, attribute as CFString, kCFBooleanFalse)
      }
      forgetAsking(pid)
    }
  }

  // As the helper quits.
  static func turnOffAll() { for pid in used.withLock({ Array($0.keys) }) { turnOff(pid, ifIdleFor: 0) } }
}

// A page lies under a few containers of the window. Its content comes with it.
func hasPage(_ window: AXUIElement, until deadline: Date = Date().addingTimeInterval(pageSearchSeconds)) -> Bool { pageArea(in: window, until: deadline) != nil }

// More than a page that answers takes.
let pageSearchSeconds = 1.5

func pageArea(in window: AXUIElement, until deadline: Date) -> AXUIElement? {
  let connection = currentConnection()
  // Before each question, since a page can have thousands of parts and an app can answer slowly.
  func goesOn() -> Bool { Date() < deadline && connection?.stopCause == nil }
  var level = [window]
  for _ in 0..<12 {
    if let page = level.first(where: { goesOn() && stringAttribute($0, kAXRoleAttribute) == "AXWebArea" }) { return page }
    level = level.prefix(40).flatMap { goesOn() ? attribute($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] : [] }
    if level.isEmpty { return nil }
  }
  return nil
}

// The text of a row that the page listens to as a whole, and that holds nothing else, takes the press of that row, which
// needs no pointer. Where more is in the row, the page may ask what exactly was clicked.
func pressableRow(around element: AXUIElement) -> AXUIElement? {
  guard stringAttribute(element, kAXRoleAttribute) == kAXStaticTextRole, let row = elementAttribute(element, kAXParentAttribute),
        stringAttribute(row, kAXRoleAttribute) == kAXGroupRole, (attribute(row, kAXChildrenAttribute) as? [AXUIElement])?.count == 1,
        actions(of: row)?.contains(kAXPressAction) == true else { return nil }
  return row
}

// A page of WebKit drops clicks in an app that is not active, or takes the first one for a wish to work in it. So the app
// is told for as long as they take that it is, and which window is its key one; nothing comes to the front. That takes a
// quarter of a second, in which the page may change, so what lies under the point is checked again at its end.
func withPagePointer(at points: [CGPoint], app: AppIdentity, target: PointerTarget, perform: () throws -> Void) throws {
  let application = AXUIElementCreateApplication(app.pid)
  func hits() -> [AXUIElement] {
    points.compactMap { point in
      var hit: AXUIElement?
      return AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit) == .success ? hit : nil
    }
  }
  guard let number = target.window, interfaces(path: app.path).contains(.webKit),
        onMain({ NSRunningApplication(processIdentifier: app.pid)?.isActive }) == false else { return try perform() }
  let before = hits()
  guard before.count == points.count, before.first.flatMap(pageEngine(of:)) == .webKit else { return try perform() }
  try withLocalActivation(window: number, app: app, makingKey: true) {
    let now = hits()
    guard now.count == before.count, zip(now, before).allSatisfy({ CFEqual($0, $1) }), windowOrigin(number) == target.origin else {
      throw HelperError(code: "stale_element", message: "The page changed right before the click, so nothing was clicked. Read it again.")
    }
    for point in points { try requireNoMenuOpener(at: point, app: app, target: target) }
    try perform()
  }
}

// A click reaches only what shows, and a page tells the place of what is scrolled out of view too. Nothing moves when the
// element shows already.
func scrollIntoPageView(_ element: AXUIElement, app: AppIdentity) throws {
  guard actions(of: element)?.contains("AXScrollToVisible") == true, pageEngine(of: element) != nil else { return }
  let before = frame(of: element)
  guard try performAXAction(element, "AXScrollToVisible") == .success else { return }
  var last = before
  for _ in 0..<10 {
    sleep(seconds: 0.03)
    let now = frame(of: element)
    // Chromium still tells it as a line at the edge where the page has not come up to date.
    let isOut = now.map { min($0.width, $0.height) <= 1 } ?? false
    if now == last, !isOut { break }
    if isOut { askForChanges(around: element, app: app) }
    last = now
  }
}

// WebKit does not tell of a list that scrolls by itself within the page, only of the page's own scroll bar. The wheel over
// the element moves whichever of them a person's would. It reaches only a window that is open.
func takesWheel(_ element: AXUIElement, app: AppIdentity) -> Bool {
  guard pageEngine(of: element) == .webKit, stringAttribute(element, kAXRoleAttribute) != kAXScrollAreaRole,
        let window = elementAttribute(element, kAXWindowAttribute), !boolAttribute(window, kAXMinimizedAttribute) else { return false }
  return onMain { NSRunningApplication(processIdentifier: app.pid)?.isHidden } == false
}

private let mostWheelAncestors = 6

// Where the wheel moves what the element is in. One that is scrolled out of view lies there in name only: WebKit brings it
// into view first, and in Chromium the list around it tells its own place.
func wheelPlace(for element: AXUIElement, app: AppIdentity) throws -> CGPoint {
  if pageEngine(of: element) == .webKit { try scrollIntoPageView(element, app: app) }
  var current: AXUIElement? = element
  for _ in 0..<mostWheelAncestors {
    guard let part = current, let box = frame(of: part) else { break }
    do {
      try requireShowing(part, app: app)
      return CGPoint(x: box.midX, y: box.midY)
    } catch let error as HelperError where error.code == "point_covered" && pageEngine(of: element) == .chromium {
      current = elementAttribute(part, kAXParentAttribute)
    }
  }
  throw HelperError(code: "point_covered", message: "This element is out of view or covered, and so is what it is in, so nothing was scrolled. Name something that shows in the same list.")
}

private let hitTries = 4
private let mostAncestors = 40

// What a pointer event is meant for, and where: at its middle, or `offset` from there.
struct Aim {
  let element: AXUIElement
  let point: CGPoint
  let offset: CGVector
  // Whether it was in a page as the event was prepared. One that is gone since says nothing of it.
  fileprivate let isInPage: Bool

  init(_ element: AXUIElement, at point: CGPoint, offset: CGVector = .zero) {
    (self.element, self.point, self.offset) = (element, point, offset)
    isInPage = pageEngine(of: element) != nil
  }
}

// What is asked before each press of a click. The first of a double click may put something else in the place of what it is for,
// or make another command of it.
func pressCheck(for aim: Aim?, count: Int, app: AppIdentity) -> () throws -> Void {
  guard let aim else { return {} }
  func names() -> [String?] { [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute].map { stringAttribute(aim.element, $0) } }
  let before = count > 1 ? names() : []
  var isFirst = true
  return {
    defer { isFirst = false }
    // A page that nobody sees tells what the first one changed only when it is asked.
    if !isFirst { askForChanges(around: aim.element, app: app) }
    // An element that answers nothing any more was only made anew, as SwiftUI does with the rows of a list.
    if !isFirst, case let now = names(), now != before, now.contains(where: { $0 != nil }) {
      throw HelperError(code: "stale_element", message: "The first click made something else of the element. Read the state before going on.")
    }
    try requireShowing(aim, app: app)
  }
}

private let pointCovered = HelperError(code: "point_covered", message: "Something else lies over the middle of this element, or it is scrolled out of view, so nothing was clicked. Scroll it into view, or close what covers it.")

// Asked right before the press: whether it still goes to what it is meant for.
func requireShowing(_ aim: Aim, app: AppIdentity) throws {
  guard aim.isInPage else { return }
  let box = pageEngine(of: aim.element) != nil ? frame(of: aim.element) : nil
  // What is out of view moves while the page settles, and trying again would not help.
  if let box, min(box.width, box.height) <= 1 { throw pointCovered }
  guard let box, elementAttribute(aim.element, kAXWindowAttribute).flatMap(frame(of:)) != nil,
        hypot(aim.point.x - aim.offset.dx - box.midX, aim.point.y - aim.offset.dy - box.midY) <= 1 else {
    throw HelperError(code: "stale_element", message: "The element moved or went away right before the click, so nothing was clicked. Try again.")
  }
  try requireShowing(aim.element, app: app, at: aim.point)
}

// Whether a click at the middle of what is in a page reaches it, and not a bar that stays over the page, or whatever lies beside the part of it that shows. `point` is another place in it than the middle.
func requireShowing(_ element: AXUIElement, app: AppIdentity, at point: CGPoint? = nil) throws {
  guard pageEngine(of: element) != nil, let box = frame(of: element) else { return }
  let point = point ?? CGPoint(x: box.midX, y: box.midY)
  guard let window = elementAttribute(element, kAXWindowAttribute), let edge = frame(of: window) else { return }
  // Chromium tells what is out of view as a line at the edge of what shows.
  guard edge.contains(point), min(box.width, box.height) > 1 else { throw pointCovered }
  for _ in 0..<hitTries {
    var hit: AXUIElement?
    // On another Space the app names nothing there, or something of another window, which leaves it open.
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(app.pid), Float(point.x), Float(point.y), &hit) == .success, let hit,
          let other = elementAttribute(hit, kAXWindowAttribute), CFEqual(other, window) else { return }
    // What contains the element answers also for a layer over it that says nothing, but for a text or a picture in a control too.
    if isPart(hit, of: element) || (isPart(element, of: hit) && standsFor(hit, element)) { return }
    // Chromium answers from what it knew and looks again meanwhile.
    sleep(seconds: 0.03)
  }
  throw pointCovered
}

private let plainContainers: Set<String> = [kAXGroupRole, kAXScrollAreaRole, kAXListRole, kAXTableRole, kAXOutlineRole]

// Whether a hit on something around the element is one on the element.
private func standsFor(_ around: AXUIElement, _ element: AXUIElement) -> Bool {
  guard let role = stringAttribute(around, kAXRoleAttribute), role != "AXWebArea" else { return false }
  return !plainContainers.contains(role) || [kAXStaticTextRole, kAXImageRole, kAXGroupRole].contains(stringAttribute(element, kAXRoleAttribute))
}

func isPart(_ inner: AXUIElement, of outer: AXUIElement) -> Bool {
  var current: AXUIElement? = inner
  for _ in 0..<mostAncestors {
    guard let element = current else { return false }
    if CFEqual(element, outer) { return true }
    current = elementAttribute(element, kAXParentAttribute)
  }
  return false
}

// Puts text in place of a range as typing does: the page hears of it and formatted text around it stays. WebKit needs neither the
// focus nor a shown window for it (macOS 27.3.1); elsewhere AppKit gives it to what has the focus. False where it is not taken.
func replaceText(_ range: CFRange, of element: AXUIElement, with text: String) throws -> Bool {
  var range = range
  guard let place = AXValueCreate(.cfRange, &range) else { return false }
  try beginEffect()
  var answer: AnyObject?
  let outcome = AXUIElementCopyParameterizedAttributeValue(element, "AXReplaceRangeWithText" as CFString,
                                                           ["AXReplacementText": text, "AXReplacementRange": place] as CFDictionary, &answer)
  if outcome == .cannotComplete { throw axFailure(outcome, "inserting the text") }
  return outcome == .success && (answer as? NSNumber)?.boolValue == true
}

let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

// Replaces the whole text of a field; nil for what is no text field, such as a slider.
func setWebKitText(_ element: AXUIElement, to text: String, app: AppIdentity) throws -> JSON? {
  guard !isSecureField(element), let role = stringAttribute(element, kAXRoleAttribute), textRoles.contains(role),
        let before = textAttribute(element, kAXValueAttribute) else { return nil }
  if before == text { return ["delivery": "unchanged", "verified": true] }
  if try takesTypingOnly(element, before: before) { try focusInWebKit(element, app: app) }
  if try isFormatted(element), let reply = try insertAtMarkers(text, element, from: before, at: nil, isWhole: true, app: app) { return reply }
  if try isFormatted(element), hasText(before) { throw notInserted }
  guard try replaceText(CFRange(location: 0, length: (before as NSString).length), of: element, with: text) else { return nil }
  // Formatted text that is empty can look like a plain field.
  return try pageTextReply(element, wanted: text, before: before, isFormatted: hasElements(element) == true || text.isEmpty && !hasText(before), app: app)
}

// The page hears nothing of a text put into its password field, whichever way, so that one is emptied and typed into
// (macOS 27.3.1). An empty text goes in as a letter that is deleted again.
func setWebKitSecret(_ element: AXUIElement, to text: String, app: AppIdentity) throws -> JSON {
  try requireTextForKeys(text)
  try focusForKeys(element, app: app)
  let outcome = try setAXAttribute(element, kAXValueAttribute, "" as NSString)
  guard outcome == .success else { throw axFailure(outcome, "emptying the field") }
  func requireFocus() throws {
    guard boolAttribute(element, kAXFocusedAttribute) else { throw HelperError(code: "outcome_unknown", message: "The field was emptied and then lost the focus. Look at a screenshot before trying again.") }
  }
  try postCheckedText(text.isEmpty ? "x" : text, app: app, check: requireFocus)
  if text.isEmpty {
    try requireFocus()
    try postKey(try KeyCombination.parse("delete"), app: app)
  }
  return ["delivery": "key_events", "verified": false]
}

// Formatted text keeps some of its spaces, such as one at its end or beside another, as ones that do not break, and between two
// paragraphs its value tells one or two breaks, whatever was typed there.
func saysSame(_ shown: String, _ wanted: String, isFormatted: Bool = false) -> Bool {
  if isFormatted, let isShown = showsBlank(wanted, in: shown) { return isShown }
  func plain(_ text: String) -> String {
    let text = text.replacingOccurrences(of: "\u{A0}", with: " ")
    return isFormatted ? text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).joined(separator: "\n") : text
  }
  return shown == wanted || plain(shown) == plain(wanted)
}

// What the field shows once the page has taken the text.
func pageTextReply(_ element: AXUIElement, wanted: String, before: String, isFormatted: Bool = false, app: AppIdentity) throws -> JSON {
  let deadline = Date().addingTimeInterval(0.5)
  var now = before, isRead = false
  while Date() < deadline {
    let shown = textAttribute(element, kAXValueAttribute)
    (now, isRead) = (shown ?? before, shown != nil)
    if isRead, now != before || wanted == before, saysSame(now, wanted, isFormatted: isFormatted) { break }
    askForChanges(around: element, app: app)
    sleep(seconds: 0.01)
  }
  // Formatted text that was empty already keeps its one break.
  guard isRead else { return unreadableReply("accessibility") }
  let wasEmpty = wanted.isEmpty && saysSame(now, wanted, isFormatted: isFormatted)
  guard now != before || wanted == before || wasEmpty else {
    throw HelperError(code: "outcome_unknown", message: "The app accepted the text, but the field still shows the old value. Read the state before trying again.")
  }
  // The page kept something else, such as a shortened text, which a plan must not go on to send.
  return saysSame(now, wanted, isFormatted: isFormatted) ? ["delivery": "accessibility", "verified": true] : ["delivery": "accessibility", "verified": false, "value": clamped(now)]
}

private let mostFocusable = 2000
private let focusSeconds = 1.5

// What has the focus in an app, as far as it tells. An app in the background names nothing in its WebKit page (macOS
// 27.3.1), while the element itself says that it has it, so all that can have it are asked (19 in 7 ms).
func readFocus(of application: AXUIElement, app: AppIdentity) -> AttributeRead {
  let told = readAttribute(application, kAXFocusedUIElementAttribute)
  guard case .absent = told, interfaces(path: app.path).contains(.webKit),
        let window = elementAttribute(application, kAXFocusedWindowAttribute) ?? windows(of: application).first else { return told }
  let deadline = Date().addingTimeInterval(focusSeconds)
  guard let page = pageArea(in: window, until: deadline) else { return Date() < deadline ? told : .unreadable(.cannotComplete) }
  let search: JSON = ["AXSearchKey": "AXKeyboardFocusableSearchKey", "AXDirection": "AXDirectionNext", "AXResultsLimit": mostFocusable]
  var found: AnyObject?
  let answer = AXUIElementCopyParameterizedAttributeValue(page, "AXUIElementsForSearchPredicate" as CFString, search as CFDictionary, &found)
  guard answer == .success || answer == .noValue else { return .unreadable(answer) }
  let candidates = found as? [AXUIElement] ?? []
  for candidate in candidates {
    guard Date() < deadline else { return .unreadable(.cannotComplete) }
    switch readAttribute(candidate, kAXFocusedAttribute) {
    case .value(let isFocused) where (isFocused as? NSNumber)?.boolValue == true: return .value(candidate)
    // A page that stopped answering would hold up each of them.
    case .unreadable(.cannotComplete): return .unreadable(.cannotComplete)
    case .value, .absent, .unreadable: break
    }
  }
  // It may be one of those that were left out.
  return candidates.count < mostFocusable ? told : .unreadable(.failure)
}

func focusedElement(of app: AppIdentity) -> AXUIElement? {
  guard case .value(let focused) = readFocus(of: AXUIElementCreateApplication(app.pid), app: app) else { return nil }
  return cfCast(focused, to: AXUIElement.self, typeID: AXUIElementGetTypeID())
}

// Sets a slider, a pop-up or nothing else; nil for a control whose value the page takes as it is, such as a field.
func setPageControl(_ element: AXUIElement, to text: String, in engine: PageEngine, app: AppIdentity) throws -> JSON? {
  switch stringAttribute(element, kAXRoleAttribute) {
  // WebKit takes the number of a slider as its value.
  case kAXSliderRole, kAXIncrementorRole: return engine == .webKit ? nil : try stepPageSlider(element, to: text, app: app)
  case kAXPopUpButtonRole: return try choosePageOption(text, in: element, of: engine, app: app)
  default: return nil
  }
}

private let mostSteps = 1000

// A slider moves by its steps alone. The first one tells how long a step is.
private func stepPageSlider(_ element: AXUIElement, to text: String, app: AppIdentity) throws -> JSON? {
  guard let start = attribute(element, kAXValueAttribute) as? Double else { return nil }
  guard let wanted = Double(text), wanted.isFinite else {
    throw HelperError(code: "invalid_request", message: "This element takes a number, not \(text).")
  }
  if start == wanted { return ["delivery": "unchanged", "verified": true] }
  let action = wanted > start ? kAXIncrementAction : kAXDecrementAction
  func read() -> Double? { attribute(element, kAXValueAttribute) as? Double }
  func value() -> Double { read() ?? start }
  // The page answers a moment after it took the steps.
  func settle(from before: Double, to expected: Double?) {
    _ = waitAsking(around: element, app: app, seconds: 0.5) { expected.map { value() == $0 } ?? (value() != before) }
  }
  let first = try performAXAction(element, action)
  // A step that may have been taken must not be followed by another way of setting it.
  if first == .cannotComplete { throw axFailure(first, "moving the slider") }
  guard first == .success else { return nil }
  settle(from: start, to: nil)
  let step = abs(value() - start)
  guard read() != nil, step > 0 else {
    throw HelperError(code: "outcome_unknown", message: "The slider was asked to move one step, but still shows the old value. Read the state before trying again.")
  }
  let left = pageSteps(from: value(), to: wanted, step: step)
  guard left <= mostSteps else {
    // Back to where it stood.
    if try performAXAction(element, action == kAXIncrementAction ? kAXDecrementAction : kAXIncrementAction) == .success { settle(from: value(), to: start) }
    throw HelperError(code: "not_settable", message: "The slider moves by \(step.formatted()), which is too fine to reach \(text) in steps. " + (read().map { "It stands at \($0.formatted())." } ?? "Where it stands cannot be read now."))
  }
  // The first step may have gone past it.
  let isPast = wanted > start ? value() > wanted : value() < wanted
  let next = isPast ? (action == kAXIncrementAction ? kAXDecrementAction : kAXIncrementAction) : action
  for _ in 0..<left {
    guard try performAXAction(element, next) == .success else { break }
  }
  if left > 0 { settle(from: start, to: wanted) }
  guard let reached = read() else {
    throw HelperError(code: "outcome_unknown", message: "The slider was moved, and its value cannot be read now. Read the state before trying again.")
  }
  return reached == wanted ? ["delivery": "accessibility", "verified": true]
    : ["delivery": "accessibility", "verified": false, "value": reached.formatted(.number.grouping(.never))]
}

// How many more steps come closest to the wanted value.
func pageSteps(from value: Double, to wanted: Double, step: Double) -> Int {
  Int(min((abs(wanted - value) / step).rounded(), Double(Int32.max)))
}

// A closed list of options takes the title of one, as typed by a person, without opening.
let choiceNeedsMenu = HelperError(code: "menu_requires_user", message: "This control does not take a choice without opening its menu. With consent to interrupt, use set_value with foreground:true and the exact title. Otherwise leave the menu closed.")

// A list adds letters to the title typed before them for a second, so another title waits until that is over.
private let typingSeconds = 1.1
// The list each app's page was last typed into.
private let typedInto = Exclusive<[pid_t: (list: AXUIElement, at: Date)]>([:])

private func choosePageOption(_ title: String, in element: AXUIElement, of engine: PageEngine, app: AppIdentity) throws -> JSON {
  func value() -> String? { stringAttribute(element, kAXValueAttribute) }
  let before = value()
  if before == title { return ["delivery": "unchanged", "verified": true] }
  // The page's own list shows its chosen option as an item. A button made to look like one does not, and typing there
  // could mean anything. In WebKit only the list tells its choice as a value.
  let isList = engine == .webKit ? before?.isEmpty == false : (attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).contains { stringAttribute($0, kAXRoleAttribute) == kAXMenuItemRole }
  guard isList, let letters = optionLetters(title, in: engine) else {
    throw choiceNeedsMenu
  }
  // Before the focus is set, so nothing can take it away meanwhile.
  let typed = typedInto.withLock { $0[app.pid] }
  if let typed, CFEqual(typed.list, element) {
    while Date() < typed.at.addingTimeInterval(typingSeconds) {
      try currentConnection()?.throwIfStopped()
      sleep(seconds: 0.05)
    }
  }
  try prepareInput(app: app, window: elementAttribute(element, kAXWindowAttribute))
  try setAXAttribute(element, kAXFocusedAttribute, kCFBooleanTrue)
  sleep(seconds: 0.05)
  guard waitAsking(around: element, app: app, seconds: focusToldSeconds, until: { focusedElement(of: app).map { CFEqual($0, element) } == true }) else {
    throw HelperError(code: "action_failed", message: "Could not focus this element, so nothing was chosen.")
  }
  defer { typedInto.withLock { $0[app.pid] = (element, Date()) } }
  try postCheckedText(letters, app: app, isForList: true)
  if waitAsking(around: element, app: app, seconds: 1, until: { value() == title }) { return ["delivery": "key_events", "verified": true] }
  guard value() != before else {
    throw HelperError(code: "outcome_unknown", message: "\"\(letters)\" was typed into the list, but it still says \"\(before ?? "")\". It may have no such option. Read it before trying again.")
  }
  throw HelperError(code: "outcome_unknown", message: "Another option was chosen: it says \"\(value() ?? "")\" now. Give the exact title, or choose with foreground:true if the user agrees.")
}

// What to type for an option. Chromium takes a space as part of a title begun less than a second before. In WebKit it opens
// the list, and the first word alone could choose another option that begins with it.
func optionLetters(_ title: String, in engine: PageEngine) -> String? {
  guard let first = title.first, !first.isWhitespace, !title.contains(where: \.isNewline),
        engine == .chromium || !title.contains(where: \.isWhitespace) else { return nil }
  return title
}

// MARK: Text at the cursor

// Puts text where the cursor is in a plain field or text area of a page, by setting the whole of it. Nil for formatted
// text, which that would flatten, and for a field that holds its text back: those get keys.
func typeIntoPage(_ element: AXUIElement, text: String, before: String, in engine: PageEngine, app: AppIdentity, over left: LeftSelection?) throws -> JSON? {
  // A field without the focus has no cursor, so the text goes to its end, except over what select_text has just left there.
  var cursor = boolAttribute(element, kAXFocusedAttribute) ? selectedRange(of: element) : nil
  if engine == .webKit, try takesTypingOnly(element, before: before) { try focusInWebKit(element, app: app) }
  if let left {
    try left.requireStill(in: element)
    cursor = left.range
  }
  let (whole, end) = inserted(text, into: before, at: cursor)
  if engine == .webKit {
    guard let role = stringAttribute(element, kAXRoleAttribute), textRoles.contains(role) else { return nil }
    if cursor?.length ?? 0 == 0, try isFormatted(element), hasPicture(in: element) != false || !hasText(before) && !isEmptyLine(before) {
      // By markers text would come before a last picture, and by numbers into the field after this one (ProseMirror). Several empty
      // lines take none at all.
      if hasLines(text) { throw needsOneLine }
      if cursor == nil { try moveCursorToEnd(of: element, app: app) }
      return nil
    }
    if try isFormatted(element), let reply = try insertAtMarkers(text, element, from: before, at: cursor, app: app) { return reply }
    // A place counted from the start can be another one here.
    if try isFormatted(element), hasText(before) { throw notInserted }
    let start = end - (text as NSString).length
    let replaced = CFRange(location: start, length: (before as NSString).length + (text as NSString).length - (whole as NSString).length)
    guard try replaceText(replaced, of: element, with: text) else { return nil }
    return try pageTextReply(element, wanted: whole, before: before, isFormatted: hasElements(element) == true, app: app)
  }
  guard isSettable(element, kAXValueAttribute), try !takesTypingOnly(element, before: before) else { return nil }
  let outcome = try setAXAttribute(element, kAXValueAttribute, whole as NSString)
  guard outcome == .success else { throw axFailure(outcome, "inserting the text") }
  let reply = try pageTextReply(element, wanted: whole, before: before, app: app)
  if !hasText(before), let typed = try retypeFormatted(element, whole, app: app) { return typed }
  var place = CFRange(location: end, length: 0)
  if reply["verified"] as? Bool == true, let range = AXValueCreate(.cfRange, &place) { try setAXAttribute(element, kAXSelectedTextRangeAttribute, range) }
  return reply
}

// The text with `addition` in place of the selection, or at the end without one that fits, and where the cursor then stands.
func inserted(_ addition: String, into text: String, at selection: CFRange?) -> (text: String, cursor: Int) {
  let whole = text as NSString
  var range = NSRange(location: whole.length, length: 0)
  if let selection, selection.location >= 0, selection.length >= 0, selection.location + selection.length <= whole.length {
    range = NSRange(location: selection.location, length: selection.length)
  }
  return (whole.replacingCharacters(in: range, with: addition), range.location + (addition as NSString).length)
}
