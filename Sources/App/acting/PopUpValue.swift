import AppKit
import ApplicationServices
import HelperLink

// Only direct, enabled leaves of the requested control. Never search an unrelated open menu.
func popUpChoice(_ title: String, in menu: AXUIElement, reader: MenuReader) throws -> AXUIElement {
  let matches = try reader.elements(menu).filter { item in
    try reader.string(item, kAXRoleAttribute) == kAXMenuItemRole &&
      reader.string(item, kAXTitleAttribute) == title
  }
  guard !title.isEmpty, matches.count == 1, let item = matches.first,
        try reader.bool(item, kAXEnabledAttribute), try reader.elements(item).isEmpty,
        let parent = try reader.element(item, kAXParentAttribute), CFEqual(parent, menu) else {
    throw HelperError(code: "not_found", message: "The pop-up has no unique enabled leaf with that exact title. No choice was made.")
  }
  return item
}

private func requirePopUpOwner(_ element: AXUIElement, app: AppIdentity) throws {
  var pid: pid_t = 0
  guard AXUIElementGetPid(element, &pid) == .success, pid == app.pid else {
    throw HelperError(code: "app_changed", message: "Could not confirm the pop-up belongs to the requested app.")
  }
}

func attachedMenus(_ control: AXUIElement, reader: MenuReader) throws -> [AXUIElement] {
  try reader.elements(control).filter { try reader.string($0, kAXRoleAttribute) == kAXMenuRole }
}

// Only an explicit foreground request can open a menu. A background request acts on an
// already exposed item or returns before dispatch, even when the menu is populated lazily.
func selectPopUpValue(_ title: String, control: AXUIElement, app: AppIdentity, session: AgentSession, foreground: Bool) throws -> JSON {
  let application = try applicationElement(app)
  try requirePopUpOwner(control, app: app)
  guard !title.isEmpty, stringAttribute(control, kAXRoleAttribute) == kAXPopUpButtonRole,
        let window = elementAttribute(control, kAXWindowAttribute), windows(of: application).contains(where: { CFEqual($0, window) }),
        let running = try runningApplication(app) else {
    throw HelperError(code: "invalid_request", message: "Selection requires a window's PopUpButton and a nonempty item title.")
  }
  try requireNoMenuShown(by: application, reader: MenuReader(appName: app.name))
  guard boolAttribute(control, kAXEnabledAttribute) else {
    throw HelperError(code: "disabled", message: "The pop-up is not enabled.")
  }
  if stringAttribute(control, kAXValueAttribute) == title { return ["verified": true, "delivery": "unchanged"] }
  let activationStart = foreground ? ProcessInfo.processInfo.systemUptime : nil
  if foreground {
    try requireUserNotWorking(in: app)
    try beginEffect()
    guard bringForward(running) else { throw HelperError(code: "action_failed", message: "The app did not come forward.") }
  }
  func checkTarget() throws {
    try AccessGate.require(app, session: session)
    try requireSameProcess(app)
    try requireScreenUnlocked("set_value", params: [:], app: app, session: session)
    try requireUserNotWorking(in: app, sinceActivation: activationStart)
    guard !foreground || onMain({ running.isActive }), boolAttribute(control, kAXEnabledAttribute),
          let owner = elementAttribute(control, kAXWindowAttribute), CFEqual(owner, window) else {
      throw HelperError(code: "app_changed", message: "The app lost focus or the pop-up moved to another window.")
    }
  }
  try checkTarget()
  let result = foreground ? try performAXAction(control, kAXPressAction) : nil
  let reader = MenuReader(appName: app.name)
  var menus: [AXUIElement] = []
  for _ in 0..<8 {
    menus = try attachedMenus(control, reader: reader)
    if !foreground || !menus.isEmpty { break }
    sleep(seconds: 0.04)
  }
  guard menus.count == 1, let menu = menus.first else {
    guard let result else {
      throw HelperError(code: "menu_requires_user", message: "No single attached menu is exposed. With consent to interrupt, use set_value with foreground:true and the exact title. Otherwise leave the menu closed.")
    }
    throw HelperError(code: "outcome_unknown", message: "The control did not expose a single attached menu (AX \(result.rawValue)). No item was pressed.")
  }
  try requirePopUpOwner(menu, app: app)
  guard let owner = try reader.element(menu, kAXParentAttribute), CFEqual(owner, control) else {
    throw HelperError(code: "outcome_unknown", message: "The menu was not attached to the requested control. No item was pressed.")
  }
  var selected = false
  defer {
    // Cancel only the menu opened here. The app can already have dismissed it.
    if foreground && !selected { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
  }
  let item: AXUIElement
  do {
    item = try popUpChoice(title, in: menu, reader: reader)
  } catch let error as HelperError where foreground && error.code == "not_found" {
    // The app came forward and its menu opened, so this is no step that did nothing.
    throw HelperError(code: "action_failed", message: error.message + " The menu was opened and closed again.")
  }
  try requirePopUpOwner(item, app: app)
  let attachedMenusNow = try attachedMenus(control, reader: reader)
  guard attachedMenusNow.count == 1, CFEqual(attachedMenusNow[0], menu),
        try CFEqual(popUpChoice(title, in: menu, reader: reader), item),
        let attached = try reader.element(menu, kAXParentAttribute), CFEqual(attached, control) else {
    throw HelperError(code: "outcome_unknown", message: "The menu changed. No item was pressed.")
  }
  try checkTarget()
  let outcome = try performAXAction(item, kAXPressAction)
  for _ in 0..<10 {
    if stringAttribute(control, kAXValueAttribute) == title {
      selected = true
      return ["delivery": "accessibility", "verified": true]
    }
    sleep(seconds: 0.05)
  }
  throw HelperError(code: "outcome_unknown", message: "The requested pop-up value was not confirmed (AX \(outcome.rawValue)). Read the value before trying again.")
}
