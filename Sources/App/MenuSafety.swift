// Menu items no agent may use, in any app: the Apple menu (Restart, Shut Down, Log Out, System Settings), whose
// effects reach the whole Mac and which loginwindow, never available, would then own; and the Services and Share
// menus, which hand the app's content to other apps past the list of apps agents may use. Reading them is
// harmless; acting on them is refused on every route: by element, by a point on an open menu, by a key that
// confirms an open menu's selection, and by a shortcut that is theirs.

import AppKit
import ApplicationServices

private let maxMenuDepth = 12

// A native menu can track the keyboard above another app without ever making its owner frontmost.
// Returning focus afterwards cannot prevent that. Refuse before dispatch, including on a press fallback.
let menuRequiresUser = HelperError(code: "menu_requires_user", message: "This action can display a menu over the user's work and intercept typing. It was not sent. Use list_menu_commands and run_menu_command, or press an exposed leaf MenuItem directly. For a PopUpButton use set_value with the exact title. Only use foreground with consent to interrupt. Do not retry with clicks or keys.")

private let menuControls: Set<String> = [kAXMenuButtonRole, kAXPopUpButtonRole, kAXComboBoxRole,
                                         kAXMenuBarItemRole, kAXMenuBarRole, kAXMenuRole]

// AXExpanded describes disclosure, including ordinary web content. Only a declared popup or
// an attached menu identifies a button as a menu opener. Text and image children are labels.
private let buttonRoles: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole]

extension MenuReader {
  func hasMenuChild(_ element: AXUIElement) throws -> Bool {
    try elements(element).contains { try string($0, kAXRoleAttribute) == kAXMenuRole }
  }

  func activationBlock(_ element: AXUIElement, role: String, submenu: Bool) throws -> HelperError? {
    if menuControls.contains(role) || submenu { return menuRequiresUser }
    guard buttonRoles.contains(role) else { return nil }
    if try value(element, kAXEnabledAttribute) as? Bool == false {
      return HelperError(code: "disabled", message: "The control is disabled. Read its state before acting.")
    }
    let kind = try string(element, "AXPopupValue")?.lowercased()
    // A dialog (for example a file chooser) is an explicit non-menu popup type.
    if try (kind != "dialog" && bool(element, "AXHasPopup")) ||
        ["true", "menu", "listbox", "tree", "grid"].contains(kind) || hasMenuChild(element) { return menuRequiresUser }
    return nil
  }
}

// AppKit can run the target and the helper in different languages. Its Services and MenuCommands
// tables on macOS supply the localized titles, including Dienste and Usługi.
private func titles(for key: String, table: String) -> Set<String> {
  var titles: Set<String> = [key]
  if let appKit = Bundle(identifier: "com.apple.AppKit") {
    for language in appKit.localizations {
      let title = appKit.localizedString(forKey: key, value: nil, table: table, localizations: [.init(identifier: language)])
      if !title.isEmpty { titles.insert(title) }
    }
  }
  return titles
}

private let shareTitles = titles(for: "Share", table: "MenuCommands")
let handOffTitles = shareTitles.union(titles(for: "Services", table: "Services"))

// Why an item may not be acted on, from where it sits: `topIndex` is its menu's place in the menu bar (nil in a
// context menu), and `submenuTitles` are the titles of the items with a submenu on its path from the menu bar,
// itself included when it opens one.
func refusedMenu(topIndex: Int?, submenuTitles: [String]) -> String? {
  if let handOff = submenuTitles.last(where: handOffTitles.contains) {
    return handOff == "Share" ? "the Share menu" : "a Services or Share menu"
  }
  if topIndex == 0 { return "the Apple menu" }
  // An unnamed app submenu has no title to distinguish it from Services.
  if topIndex == 1, submenuTitles.contains("") { return "an unnamed app submenu" }
  return nil
}

// How long a check may read before it refuses, apart from the search for refused shortcuts, which has its own.
private let menuCheckSeconds = 2.0

// The reads of the menu check. Unlike `attribute`, they tell an attribute the element lacks from one the app could
// not give, and each one checks the check's deadline before and after it, since one call can wait for an app that
// does not answer: a check that could not read all it needs refuses, because what it missed may be a refused item.
struct MenuReader {
  typealias Copy = (AXUIElement, String) -> AttributeRead
  let appName: String
  let deadline: Date
  private var copy: Copy

  init(appName: String, seconds: TimeInterval = menuCheckSeconds, copy: @escaping Copy = readAttribute) {
    self.appName = appName
    deadline = Date().addingTimeInterval(seconds)
    self.copy = copy
  }

  // The same check, answering what a batched read of `element` already holds without asking the app again. What
  // that read could not get stays unreadable, so the check refuses as it would have.
  func answering(from attributes: ElementAttributes, of element: AXUIElement) -> MenuReader {
    var reader = self
    let ask = copy
    reader.copy = { target, name in
      if CFEqual(target, element), let read = attributes.read(name) { return read }
      return ask(target, name)
    }
    return reader
  }

  func value(_ element: AXUIElement, _ name: String) throws -> AnyObject? {
    try requireTime()
    let read = copy(element, name)
    try requireTime()
    switch read {
    case .value(let value): return value
    case .absent: return nil
    case .unreadable(let result): throw unreadable(result)
    }
  }

  func string(_ element: AXUIElement, _ name: String) throws -> String? {
    guard let value = try value(element, name) else { return nil }
    guard let text = value as? String else { throw unexpected(name) }
    return text.isEmpty ? nil : text
  }

  func bool(_ element: AXUIElement, _ name: String) throws -> Bool {
    guard let value = try value(element, name) else { return false }
    guard let flag = value as? Bool else { throw unexpected(name) }
    return flag
  }

  func element(_ element: AXUIElement, _ name: String) throws -> AXUIElement? {
    guard let value = try value(element, name) else { return nil }
    guard let found = cfCast(value, to: AXUIElement.self, typeID: AXUIElementGetTypeID()) else { throw unexpected(name) }
    return found
  }

  func elements(_ element: AXUIElement, _ name: String = kAXChildrenAttribute) throws -> [AXUIElement] {
    guard let value = try value(element, name) else { return [] }
    let list = value as? [AnyObject]
    let found = list?.compactMap { cfCast($0, to: AXUIElement.self, typeID: AXUIElementGetTypeID()) }
    guard let list, let found, found.count == list.count else { throw unexpected(name) }
    return found
  }

  private func requireTime() throws {
    guard Date() < deadline else {
      throw HelperError(code: "timeout", message: "\(appName)'s menus could not be read in time to check that this is not an item of the Apple, Services or Share menu, so nothing was done. Try again in a moment.")
    }
  }

  private func unreadable(_ result: AXError) -> HelperError {
    switch result {
    case .invalidUIElement:
      return HelperError(code: "stale_element", message: "An element or menu the check needed went away while it was read, so nothing was done. Read the window state again.")
    case .apiDisabled:
      return axFailure(result, "checking the menus")
    case .cannotComplete:
      return HelperError(code: "timeout", message: "\(appName) did not answer while its menus were checked for items of the Apple, Services or Share menu, so nothing was done. Try again in a moment.")
    default:
      return HelperError(code: "action_failed", message: "\(appName)'s menus could not be read to check for items of the Apple, Services or Share menu (AX error \(result.rawValue)), so nothing was done.")
    }
  }

  private func unexpected(_ name: String) -> HelperError {
    HelperError(code: "action_failed", message: "\(appName) answered \(name) with something other than expected while its menus were checked, so nothing was done.")
  }
}

// The way up from an element ends at the app's menu bar, at a window or the app, or nowhere it can prove:
// `menuBar` is a top-level menu found among the menu bar's items, at that place; `outsideMenuBar` is a control in a
// window, a context menu or an item of the app's own status menus, whose path alone decides.
private enum MenuPlace {
  case menuBar(index: Int)
  case outsideMenuBar
}

// How far up the check follows an element: far enough for a control deep in web content, and a bound for an app
// whose parents loop.
private let maxAncestorDepth = 256

// Check the place first, even for an action that can open a menu: an item in the Apple menu, or under a Services or Share submenu,
// whether in the menu bar or in a context menu, or a Share button in a toolbar. Only a way up that ends at the menu
// bar, a window or the app decides; one that breaks off (no parent), runs past the depth bound or meets a menu bar
// the app does not list is refused, since the item could belong to any menu.
func requireAllowedMenu(_ element: AXUIElement, in application: AXUIElement, reader: MenuReader, activating: Bool = true) throws {
  // Each element on the way up with its role, read once.
  let ownRole = try reader.string(element, kAXRoleAttribute)
  var chain = [(element: element, role: ownRole ?? "")]
  var place: MenuPlace?
  if ownRole == kAXApplicationRole { place = .outsideMenuBar }
  while place == nil {
    let current = chain[chain.count - 1].element
    guard chain.count <= maxAncestorDepth else { throw untraceable(reader.appName, "nests deeper than \(maxAncestorDepth) levels") }
    guard let parent = try reader.element(current, kAXParentAttribute) else {
      throw untraceable(reader.appName, "has no parent, so its menu is unknown")
    }
    let parentRole = try reader.string(parent, kAXRoleAttribute)
    switch parentRole {
    case kAXMenuBarRole:
      place = try menuBarPlace(of: current, in: parent, application: application, reader: reader)
    case kAXWindowRole, kAXApplicationRole:
      place = .outsideMenuBar
    default:
      chain.append((parent, parentRole ?? ""))
    }
  }
  var shareButton = false
  var submenuTitles: [String] = []
  var blocked: HelperError?
  var insideItem = false
  for (item, role) in chain {
    // A hit on a label inside a toolbar's Share button acts on the button too.
    if role == kAXToolbarRole, shareButton { throw refusal("the Share button") }
    if role == kAXButtonRole || role == kAXMenuButtonRole {
      let label = try reader.string(item, kAXDescriptionAttribute) ?? reader.string(item, kAXTitleAttribute) ?? ""
      if shareTitles.contains(label) { shareButton = true }
    }
    let submenu = try role == kAXMenuItemRole && reader.hasMenuChild(item)
    if submenu { submenuTitles.append(try reader.string(item, kAXTitleAttribute) ?? "") }
    // A label inside a button activates it. A leaf command inside a menu activates only the command,
    // but every ancestor still counts for the Apple, Services and Share restrictions.
    if activating, !insideItem {
      if blocked == nil { blocked = try reader.activationBlock(item, role: role, submenu: submenu) }
      if role == kAXMenuItemRole { insideItem = true }
    }
  }
  var topIndex: Int?
  if case .menuBar(let index) = place { topIndex = index }
  if let menu = refusedMenu(topIndex: topIndex, submenuTitles: submenuTitles.reversed()) { throw refusal(menu) }
  if let blocked { throw blocked }
}

// `top` sits in `bar`: the app's menu bar, where its place must be found, or the bar of its own status items, which
// holds no Apple menu. Any other menu bar is not the app's to tell.
private func menuBarPlace(of top: AXUIElement, in bar: AXUIElement, application: AXUIElement, reader: MenuReader) throws -> MenuPlace {
  if let menuBar = try reader.element(application, kAXMenuBarAttribute), CFEqual(menuBar, bar) {
    guard let index = try reader.elements(menuBar).firstIndex(where: { CFEqual($0, top) }) else {
      throw untraceable(reader.appName, "is in a menu that its menu bar does not list")
    }
    return .menuBar(index: index)
  }
  if let extras = try reader.element(application, "AXExtrasMenuBar"), CFEqual(extras, bar) { return .outsideMenuBar }
  throw untraceable(reader.appName, "is in a menu bar that is not the app's")
}

private func untraceable(_ appName: String, _ why: String) -> HelperError {
  HelperError(code: "not_allowed", message: "This element of \(appName) \(why), so it cannot be told apart from an item of the Apple, Services or Share menu, and nothing was done. Read the state again, or use list_menu_commands and run_menu_command.")
}

// `shortcut` names the combination when a key, not an element, was refused.
private func refusal(_ menu: String, shortcut: KeyCombination? = nil) -> HelperError {
  let what = menu.hasSuffix("button")
    ? "The Share button is never available to agents: it hands content to other apps."
    : "Items in \(menu) are never available to agents: they act on the whole Mac or hand content to other apps."
  let key = shortcut.map { "\($0.text) is the shortcut of an item in \(menu). " } ?? ""
  return HelperError(code: "not_allowed", message: key + what + " Ask the user to do it.")
}

func requireAllowedMenu(_ element: AXUIElement, app: AppIdentity, activating: Bool = true) throws {
  try requireAllowedMenu(element, in: AXUIElementCreateApplication(app.pid), reader: MenuReader(appName: app.name), activating: activating)
}

private let pointRoles = menuControls.union(buttonRoles).union([kAXMenuItemRole])
// A menu item's or button's text and image lie a level or two below it.
private let pointAncestorDepth = 3

// What lies under a point on the screen, checked when it is part of a menu or a button, since a click there acts
// on it as a press would. The hit may be a part of the item, such as its image or text, so its ancestors up to the
// window are looked at too.
func requireAllowedPoint(_ point: CGPoint, app: AppIdentity, foreground: Bool = false, target: PointerTarget? = nil) throws {
  let application = AXUIElementCreateApplication(app.pid)
  let reader = MenuReader(appName: app.name)
  var hit: AXUIElement?
  let hitFound = AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit) == .success
  let found = hitFound ? hit : nil
  let foundRole = try found.flatMap { try reader.string($0, kAXRoleAttribute) } ?? ""
  // AppKit sometimes returns a bare menu bar over a covered control. Validate
  // the target's geometry even if a different window of the app is on top.
  if !foreground, let target,
     try foundRole == kAXMenuBarRole || answersForAnotherWindow(found, role: foundRole, at: point, target: target.window, pid: app.pid, reader: reader) {
    try requireNoMenuUnder(point, app: app, application: application, reader: reader,
                           barHit: foundRole == kAXMenuBarRole ? target : nil)
    guard let window = windows(of: application).first(where: { windowNumber(of: $0) == target.window }) else {
      if foundRole == kAXMenuBarRole { throw menuRequiresUser }
      throw HelperError(code: "stale_element", message: "The window is gone. Read the state again.")
    }
    try checkWindowControls(at: point, window: window, application: application, reader: reader)
    return
  }
  guard let found else {
    return try requireNoMenuUnder(point, app: app, application: application, reader: reader)
  }
  if [kAXWindowRole, kAXApplicationRole].contains(foundRole) {
    return try requireNoMenuUnder(point, app: app, application: application, reader: reader)
  }
  var element = found
  for _ in 0..<pointAncestorDepth {
    let role = try reader.string(element, kAXRoleAttribute) ?? ""
    if pointRoles.contains(role) { return try requireAllowedMenu(element, in: application, reader: reader, activating: !foreground) }
    guard role != kAXWindowRole, let parent = try reader.element(element, kAXParentAttribute) else {
      // An element outside any window may be part of a menu.
      if role != kAXWindowRole { try requireNoMenuUnder(point, app: app, application: application, reader: reader) }
      return
    }
    element = parent
  }
  // No menu item, button or window within reach above the hit: what it belongs to is unknown.
  try requireNoMenuUnder(point, app: app, application: application, reader: reader)
}

// Whether another window of the app lies over the window numbered `target` at `point` and the hit test answered for
// it. A sheet is a window of its own for the window server but part of its window for Accessibility, so a hit in it
// still belongs to the target.
private func answersForAnotherWindow(_ hit: AXUIElement?, role: String, at point: CGPoint, target: CGWindowID?, pid: pid_t, reader: MenuReader) throws -> Bool {
  guard let target, let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
    let top = ownWindowOnTop(listed, at: point, pid: pid), top != target else { return false }
  guard let hit else { return true }
  let window = role == kAXWindowRole ? hit : try reader.element(hit, kAXWindowAttribute)
  return window.flatMap(windowNumber(of:)) != target
}

// The number of the window of `pid` on top at `point`, below menu level, given the on-screen windows front to back
// as CGWindowListCopyWindowInfo lists them; nil when none of its windows is there. Menus and windows at menu level
// are requireNoMenuUnder's to judge.
func ownWindowOnTop(_ windows: [[String: Any]], at point: CGPoint, pid: pid_t) -> CGWindowID? {
  let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
  let top = windows.first { info in
    guard (info[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }) == pid,
      (info[kCGWindowLayer as String] as? Int ?? 0) < menuLevel,
      (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
      let bounds = info[kCGWindowBounds as String] as? NSDictionary,
      let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
    return frame.contains(point)
  }
  return (top?[kCGWindowNumber as String] as? Int).map { CGWindowID($0) }
}

func isWindowPoint(_ point: CGPoint, target: PointerTarget, pid: pid_t, screens: [Display], windows: [[String: Any]]) -> Bool {
  guard let number = target.window, screens.contains(where: {
    $0.visible.contains(point) && point.y >= $0.frame.minY + 32
  }) else { return false }
  return windows.contains { info in
    guard info[kCGWindowNumber as String] as? CGWindowID == number, info[kCGWindowOwnerPID as String] as? pid_t == pid,
          info[kCGWindowLayer as String] as? Int == 0, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
          let box = CGRect(dictionaryRepresentation: bounds) else { return false }
    return box.origin == target.origin && box.contains(point)
  }
}

// Check every overlapping control in the target window, including buttons under a label.
private func checkWindowControls(at point: CGPoint, window: AXUIElement, application: AXUIElement, reader: MenuReader) throws {
  var pending = [window]
  var visited = Set<AXUIElement>()
  while let parent = pending.popLast() {
    guard visited.insert(parent).inserted else { continue }
    for child in try reader.elements(parent) {
      if let box = frame(of: child), !box.contains(point) { continue }
      if pointRoles.contains(try reader.string(child, kAXRoleAttribute) ?? "") {
        try requireAllowedMenu(child, in: application, reader: reader)
      }
      pending.append(child)
    }
  }
}

// When Accessibility cannot tell what is under a point, as in many custom views and web content, or gives only the
// window, the click goes on unless one of the app's menus is open or one of its windows at menu level covers the
// point: the item there cannot be checked then.
private func requireNoMenuUnder(_ point: CGPoint, app: AppIdentity, application: AXUIElement, reader: MenuReader,
                                barHit: PointerTarget? = nil) throws {
  let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
  guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
    throw HelperError(code: "action_failed", message: "The window server's list of windows could not be read to check what lies under that point, so nothing was clicked.")
  }
  if let barHit, !isWindowPoint(point, target: barHit, pid: app.pid, screens: displays(), windows: windows) {
    throw menuRequiresUser
  }
  let menuWindow = windows.contains { info in
    guard (info[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }) == app.pid,
      (info[kCGWindowLayer as String] as? Int ?? 0) >= menuLevel,
      let bounds = info[kCGWindowBounds as String] as? NSDictionary,
      let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
    return frame.contains(point)
  }
  if try !shownMenus(of: application, reader: reader).isEmpty {
    throw HelperError(code: "not_allowed", message: "\(app.name) has a menu open and what lies under that point cannot be read, so nothing was clicked: it could be an item in the Apple, Services or Share menu. Close the menu with press_key escape, or choose its item with press.")
  }
  if menuWindow {
    throw HelperError(code: "not_allowed", message: "A window of \(app.name) at menu level covers that point and what lies there cannot be read, so nothing was clicked: it could be an item in the Apple, Services or Share menu. Use press on an element instead, or wait until that window is gone.")
  }
}

// Every click and drag goes out through these, wherever its point came from (coordinates or an element's
// center), so what lies under each point is checked right before the events are posted.
func postAllowedClick(at point: CGPoint, app: AppIdentity, target: PointerTarget, count: Int, style: ClickStyle = ClickStyle()) throws {
  try requireAllowedPoint(point, app: app, target: target)
  guard style.uncounted, try usesCustomWindowRuntime(app) else {
    return try postClick(at: point, target: target, app: app, count: count, style: style)
  }
  guard let number = target.window, let window = windows(of: AXUIElementCreateApplication(app.pid)).first(where: { windowNumber(of: $0) == number }),
        let original = frame(of: window), original.origin == target.origin, original.contains(point) else {
    throw HelperError(code: "stale_element", message: "The window changed. Read it again before clicking.")
  }
  try withVisibleClick(app: app, window: window, number: number, original: original, point: point) { box, location in
    let current = PointerTarget(window: number, origin: box.origin)
    try requireAllowedPoint(location, app: app, target: current)
    try requireClickWindow(app: app, window: window, number: number, box: box)
    guard clickIsExposed(location, number: number) else { throw coveredClick }
    try postClick(at: location, target: current, app: app, count: count, style: style)
  }
}

func postAllowedForegroundClick(at point: CGPoint, app: AppIdentity, window: AXUIElement, count: Int, style: ClickStyle) throws {
  try requireAllowedPoint(point, app: app, foreground: true)
  try postForegroundClick(at: point, window: window, app: app, count: count, style: style)
}

func postAllowedDrag(from start: CGPoint, to end: CGPoint, app: AppIdentity, target: PointerTarget) throws {
  try requireAllowedPoint(start, app: app, target: target)
  try requireAllowedPoint(end, app: app, target: target)
  try postDrag(from: start, to: end, target: target, app: app)
}

// The Apple menu's shortcuts as macOS defines them: Log Out, Log Out without asking, Lock Screen, Force Quit, and
// force quitting the app in front.
let appleMenuShortcuts: [KeyCombination] = [
  KeyCombination(modifiers: [.shift, .cmd], key: "q"),
  KeyCombination(modifiers: [.alt, .shift, .cmd], key: "q"),
  KeyCombination(modifiers: [.ctrl, .cmd], key: "q"),
  KeyCombination(modifiers: [.alt, .cmd], key: "escape"),
  KeyCombination(modifiers: [.alt, .shift, .cmd], key: "escape"),
]

// The refused menu a combination is the shortcut of, among the Apple menu's own and those of the app's refused
// items, given as each item's shortcut text and menu.
func refusedMenu(for combination: KeyCombination, among refused: [(shortcut: String, menu: String)]) -> String? {
  if appleMenuShortcuts.contains(combination) { return "the Apple menu" }
  // shortcutText writes what parse reads; a text it cannot read names no key an agent can send.
  return refused.first { (try? KeyCombination.parse($0.shortcut)) == combination }?.menu
}

private let confirmingKeys: Set<String> = ["return", "space"]
// The focused controls that return or space would open a menu from. In a combo box, which is a text field with a
// list, they commit and type, so it stays out here while a press or click on it is still checked.
private let keyActivationRoles = pointRoles.subtracting([kAXComboBoxRole])

// A key the app's menus answer to: a shortcut of a refused item, or a key that confirms the selected item of an
// open menu when that item is refused. Other keys go to the focused view and are not looked at.
func requireAllowedKey(_ combination: KeyCombination, app: AppIdentity) throws {
  guard confirmingKeys.contains(combination.key) || combination.isShortcut else { return }
  if let menu = refusedMenu(for: combination, among: []) { throw refusal(menu, shortcut: combination) }
  let application = try applicationElement(app)
  try requireAllowedKey(combination, application: application, appName: app.name)
}

func requireAllowedKey(_ combination: KeyCombination, application: AXUIElement, appName: String,
                       copy: @escaping MenuReader.Copy = readAttribute, shortcutSeconds: TimeInterval = refusedSearchSeconds) throws {
  if combination == KeyCombination(modifiers: [.ctrl], key: "return") { throw menuRequiresUser }
  if confirmingKeys.contains(combination.key) {
    let reader = MenuReader(appName: appName, copy: copy)
    if let item = try selectedMenuItem(of: application, reader: reader) {
      try requireAllowedMenu(item, in: application, reader: reader)
    } else if combination.modifiers.isEmpty, let focus = try reader.element(application, kAXFocusedUIElementAttribute),
              keyActivationRoles.contains(try reader.string(focus, kAXRoleAttribute) ?? "") {
      try requireAllowedMenu(focus, in: application, reader: reader)
    }
  }
  guard combination.isShortcut else { return }
  if let menu = refusedMenu(for: combination, among: []) { throw refusal(menu, shortcut: combination) }
  let refused = try refusedShortcuts(of: application, reader: MenuReader(appName: appName, seconds: shortcutSeconds, copy: copy))
  if let menu = refusedMenu(for: combination, among: refused) { throw refusal(menu, shortcut: combination) }
}

let refusedSearchSeconds = 1.0

// Collect the Apple menu and named handoffs, including nested submenus of the application menu.
// An app without a menu bar has no such items; one whose menu bar or menus cannot be read in full is refused.
private func refusedShortcuts(of application: AXUIElement, reader: MenuReader) throws -> [(shortcut: String, menu: String)] {
  guard let bar = try reader.element(application, kAXMenuBarAttribute) else { return [] }
  var found: [(shortcut: String, menu: String)] = []
  // Every item under `parent`, an item or a menu bar item whose child is its menu.
  func collect(_ parent: AXUIElement, menu: String, depth: Int) throws {
    guard depth < maxMenuDepth else {
      throw HelperError(code: "timeout", message: "\(reader.appName)'s Apple, Services and Share menus nest too deep to check that the key is not one of their shortcuts, so it was not sent.")
    }
    for list in try reader.elements(parent) {
      for item in try reader.elements(list) {
        if let shortcut = try shortcutText(of: item, reading: reader.value) { found.append((shortcut: shortcut, menu: menu)) }
        try collect(item, menu: menu, depth: depth + 1)
      }
    }
  }
  func inspect(_ parent: AXUIElement, index: Int, path: [String]) throws {
    if let menu = refusedMenu(topIndex: index, submenuTitles: path) {
      try collect(parent, menu: menu, depth: path.count + 1)
      return
    }
    guard path.isEmpty || index == 1 else { return }
    guard path.count < maxMenuDepth else {
      throw HelperError(code: "timeout", message: "The app menu nests too deeply to check the shortcut. No key was sent.")
    }
    for list in try reader.elements(parent) {
      for item in try reader.elements(list) {
        let title = try reader.string(item, kAXTitleAttribute) ?? ""
        try inspect(item, index: index, path: path + [title])
      }
    }
  }
  for (index, top) in try reader.elements(bar).enumerated() {
    try inspect(top, index: index, path: [])
  }
  return found
}

// Typed text goes out as keys. In an open menu letters select an item by its name and a space confirms the selection,
// so text with a space is refused while the app shows a menu, or while it cannot be told whether it shows one.
func postAllowedText(_ text: String, app: AppIdentity) throws {
  if text.contains(" ") {
    try requireNoMenuShown(by: AXUIElementCreateApplication(app.pid), appName: app.name)
  }
  try postText(text, app: app)
}

func requireNoMenuShown(by application: AXUIElement, appName: String, copy: @escaping MenuReader.Copy = readAttribute) throws {
  guard try shownMenus(of: application, reader: MenuReader(appName: appName, copy: copy)).isEmpty else {
    throw HelperError(code: "not_allowed", message: "\(appName) has a menu open, where a space confirms the selected item. Close the menu first, or choose its item with press.")
  }
}

// The menus the app shows: context menus, and the menu of the menu bar item that is open.
private func shownMenus(of application: AXUIElement, reader: MenuReader) throws -> [AXUIElement] {
  var menus: [AXUIElement] = []
  for child in try reader.elements(application) where try reader.string(child, kAXRoleAttribute) == kAXMenuRole {
    menus.append(child)
  }
  if let bar = try reader.element(application, kAXMenuBarAttribute) {
    for top in try reader.elements(bar) where try reader.bool(top, kAXSelectedAttribute) {
      menus += try reader.elements(top)
    }
  }
  return menus
}

// The item an open menu has selected, in the menu bar or a context menu, deepest submenu first.
private func selectedMenuItem(of application: AXUIElement, reader: MenuReader) throws -> AXUIElement? {
  var menus = try shownMenus(of: application, reader: reader)
  var selected: AXUIElement?
  for _ in 0..<maxMenuDepth {
    var next: AXUIElement?
    search: for menu in menus {
      for item in try reader.elements(menu) where try reader.bool(item, kAXSelectedAttribute) {
        next = item
        break search
      }
    }
    guard let item = next else { return selected }
    selected = item
    menus = try reader.elements(item)
  }
  // Still deeper: the item a key would confirm lies past what was read.
  throw HelperError(code: "not_allowed", message: "\(reader.appName)'s open menus nest too deep to tell which item the key would confirm, so it was not sent. Close the menu with press_key escape, or choose its item with press.")
}
