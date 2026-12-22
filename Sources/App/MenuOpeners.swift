// Controls that open a menu. A native menu can track the keyboard above another app without ever making its owner
// frontmost, so a menu opened in the background takes what the user is typing, and returning the focus afterwards
// cannot prevent that. Such an action is refused before anything is sent, on every route: a press, a click or drag at
// a point, and a key that activates the focused control. The commands in the menus stay reachable: they run without
// opening one.

import AppKit
import ApplicationServices

let menuRequiresUser = HelperError(code: "menu_requires_user", message: "This would open a menu over the user's work and catch their typing, so it was not sent. Run the command with press and menu, press an exposed MenuItem, or give a PopUpButton its title with set_value. Use foreground only when the user agreed or list_apps says screen_free.")

private let menuControls: Set<String> = [kAXMenuButtonRole, kAXPopUpButtonRole, kAXComboBoxRole,
                                         kAXMenuBarItemRole, kAXMenuBarRole, kAXMenuRole]

// AXExpanded describes disclosure, including ordinary web content. Only a declared popup or
// an attached menu identifies a button as a menu opener. Text and image children are labels.
private let buttonRoles: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole]

extension MenuReader {
  func hasMenuChild(_ element: AXUIElement) throws -> Bool {
    try known { try elements(element).contains { try string($0, kAXRoleAttribute) == kAXMenuRole } } ?? false
  }

  // Why acting on this element itself is refused, by its role; nil when it is not. What the app cannot tell counts as
  // no menu, except for an item of a menu, which often has a submenu: it must show that it has none.
  func activationBlock(_ element: AXUIElement, role: String) throws -> HelperError? {
    if menuControls.contains(role) { return menuRequiresUser }
    if role == kAXMenuItemRole { return try elements(element).contains { try string($0, kAXRoleAttribute) == kAXMenuRole } ? menuRequiresUser : nil }
    guard buttonRoles.contains(role) else { return nil }
    if try known({ try value(element, kAXEnabledAttribute) }) as? Bool == false {
      return HelperError(code: "disabled", message: "The control is disabled. Read its state before acting.")
    }
    let kind = try known { try string(element, "AXPopupValue") }?.lowercased()
    // A dialog (for example a file chooser) is an explicit non-menu popup type.
    if try (kind != "dialog" && known { try bool(element, "AXHasPopup") } == true) ||
        ["true", "menu", "listbox", "tree", "grid"].contains(kind) || hasMenuChild(element) { return menuRequiresUser }
    return nil
  }
}

// How long a check may read before it gives up.
private let menuCheckSeconds = 2.0

// Reads that tell an attribute the element lacks from one the app could not give, within a deadline checked before and
// after each, since one call can wait for an app that does not answer.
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

  // The same reader, answering what a batched read of `element` already holds without asking the app again.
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

  // For a check that goes on without what the app cannot give. An app that does not answer still ends it, since the
  // action would only wait for it again.
  func known<T>(_ read: () throws -> T?) throws -> T? {
    do {
      return try read()
    } catch let error as HelperError where error.code == "action_failed" {
      return nil
    }
  }

  private func requireTime() throws {
    guard Date() < deadline else {
      throw HelperError(code: "timeout", message: "\(appName) answers too slowly, so nothing was done. Try again in a moment.")
    }
  }

  private func unreadable(_ result: AXError) -> HelperError {
    switch result {
    case .invalidUIElement:
      return HelperError(code: "stale_element", message: "The element went away while it was read, so nothing was done. Read the window state again.")
    case .apiDisabled:
      return axFailure(result, "reading the app")
    case .cannotComplete:
      return HelperError(code: "timeout", message: "\(appName) did not answer, so nothing was done. Try again in a moment.")
    default:
      return HelperError(code: "action_failed", message: "\(appName) could not give what was asked for (AX error \(result.rawValue)), so nothing was done.")
    }
  }

  private func unexpected(_ name: String) -> HelperError {
    HelperError(code: "action_failed", message: "\(appName) answered \(name) with something other than expected, so nothing was done.")
  }
}

// How far up a part of a control, such as a button's label or image, is followed to the control itself.
private let openerDepth = 6
private let endsOfControls: Set<String> = [kAXWindowRole, kAXApplicationRole, kAXSheetRole]

// Refuses an element that opens a menu, or is part of one that does: a press or click on a button's label acts on the
// button.
func requireNoMenuOpener(_ element: AXUIElement, reader: MenuReader) throws {
  var current = element
  for _ in 0..<openerDepth {
    let role = try reader.known { try reader.string(current, kAXRoleAttribute) } ?? ""
    if endsOfControls.contains(role) { return }
    if let block = try reader.activationBlock(current, role: role) { throw block }
    // A command inside a menu runs only itself.
    if role == kAXMenuItemRole { return }
    guard let parent = try reader.known({ try reader.element(current, kAXParentAttribute) }) else { return }
    current = parent
  }
}

// What lies under a point on the screen, since a click there acts on it as a press would.
func requireNoMenuOpener(at point: CGPoint, app: AppIdentity, target: PointerTarget) throws {
  let application = AXUIElementCreateApplication(app.pid)
  let reader = MenuReader(appName: app.name)
  var hit: AXUIElement?
  let found = AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit) == .success ? hit : nil
  let role = try found.flatMap { found in try reader.known { try reader.string(found, kAXRoleAttribute) } } ?? ""
  // AppKit sometimes answers with a bare menu bar over a covered control, or with another window of the app that lies
  // on top. The control in the window the click goes to is then looked up from that window.
  if try role == kAXMenuBarRole || answersForAnotherWindow(found, role: role, at: point, target: target.window, pid: app.pid, reader: reader) {
    if role == kAXMenuBarRole {
      let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
      guard isWindowPoint(point, target: target, pid: app.pid, screens: displays(), windows: listed) else { throw menuRequiresUser }
    }
    guard let window = windows(of: application).first(where: { windowNumber(of: $0) == target.window }) else {
      throw HelperError(code: "stale_element", message: "The window is gone. Read the state again.")
    }
    return try requireNoMenuOpener(at: point, in: window, reader: reader)
  }
  if let found { try requireNoMenuOpener(found, reader: reader) }
}

// Every control of the window that holds the point, including buttons under a label.
func requireNoMenuOpener(at point: CGPoint, in window: AXUIElement, reader: MenuReader) throws {
  var pending = [window]
  var visited = Set<AXUIElement>()
  while let parent = pending.popLast() {
    guard visited.insert(parent).inserted else { continue }
    for child in try reader.known({ try reader.elements(parent) }) ?? [] {
      if let box = frame(of: child), !box.contains(point) { continue }
      if let block = try reader.activationBlock(child, role: reader.known { try reader.string(child, kAXRoleAttribute) } ?? "") { throw block }
      pending.append(child)
    }
  }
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
// as CGWindowListCopyWindowInfo lists them; nil when none of its windows is there. Menus are left out.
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

// The background clicks and drags, wherever their point came from (coordinates or an element's center), so what lies
// under each point is checked right before the events are posted.
func postCheckedClick(at point: CGPoint, app: AppIdentity, target: PointerTarget, count: Int, style: ClickStyle = ClickStyle()) throws {
  try requireNoMenuOpener(at: point, app: app, target: target)
  guard style.uncounted, try usesCustomWindowRuntime(app) else {
    return try postClick(at: point, target: target, app: app, count: count, style: style)
  }
  guard let number = target.window, let window = windows(of: AXUIElementCreateApplication(app.pid)).first(where: { windowNumber(of: $0) == number }),
        let original = frame(of: window), original.origin == target.origin, original.contains(point) else {
    throw HelperError(code: "stale_element", message: "The window changed. Read it again before clicking.")
  }
  // The window must stay uncovered while it is clicked.
  try UsersView.whileForward {
    try withVisibleClick(app: app, window: window, number: number, original: original, point: point) { box, location in
      let current = PointerTarget(window: number, origin: box.origin)
      try requireNoMenuOpener(at: location, app: app, target: current)
      try requireClickWindow(app: app, window: window, number: number, box: box)
      guard clickIsExposed(location, number: number) else { throw coveredClick }
      try postClick(at: location, target: current, app: app, count: count, style: style)
    }
  }
}

func postCheckedDrag(from start: CGPoint, to end: CGPoint, app: AppIdentity, target: PointerTarget) throws {
  try requireNoMenuOpener(at: start, app: app, target: target)
  try requireNoMenuOpener(at: end, app: app, target: target)
  try postDrag(from: start, to: end, target: target, app: app)
}

// Control-return opens a context menu, and return or space activates a focused button. In a combo box, which is a text
// field with a list, they commit and type.
func requireNoMenuKey(_ combination: KeyCombination, app: AppIdentity) throws {
  try requireNoMenuKey(combination, application: applicationElement(app), reader: MenuReader(appName: app.name))
}

func requireNoMenuKey(_ combination: KeyCombination, application: AXUIElement, reader: MenuReader) throws {
  if combination == KeyCombination(modifiers: [.ctrl], key: "return") { throw menuRequiresUser }
  guard combination.modifiers.isEmpty, ["return", "space"].contains(combination.key),
        let focus = try reader.known({ try reader.element(application, kAXFocusedUIElementAttribute) }),
        let role = try reader.known({ try reader.string(focus, kAXRoleAttribute) }), role != kAXComboBoxRole,
        let block = try reader.activationBlock(focus, role: role) else { return }
  throw block
}

// Letters pick an item in an open menu and a space runs it, so text is typed only while none is open.
func postCheckedText(_ text: String, app: AppIdentity, check: () throws -> Void = {}) throws {
  try requireNoMenuShown(by: AXUIElementCreateApplication(app.pid), reader: MenuReader(appName: app.name))
  try postText(text, app: app, check: check)
}

func requireNoMenuShown(by application: AXUIElement, reader: MenuReader) throws {
  guard try shownMenus(of: application, reader: reader).isEmpty else {
    throw HelperError(code: "not_allowed", message: "\(reader.appName) has a menu open. Close it with press_key escape, or press its item.")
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
