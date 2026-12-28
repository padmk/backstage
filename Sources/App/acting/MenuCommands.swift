// An app's menu bar as a list of commands with their shortcuts, and running one by its path or shortcut. Almost
// everything an app can do is in its menus, so this tells an agent what any app offers without exploring its
// window, and keeps working when an app changes its layout. Menus are never opened on screen and shortcuts are
// never typed: commands run by pressing their item through Accessibility.

import AppKit
import ApplicationServices

private let maxDepth = 6
private let listSeconds = 3.0

// AXMenuItemCmdModifiers: Command is implied unless its "no command" bit is set.
private let shiftBit = 1, optionBit = 2, controlBit = 4, noCommandBit = 8

// Keys a shortcut can name by virtual key code rather than by character.
private let namedKeys: [Int: String] = [
  36: "return", 48: "tab", 49: "space", 51: "delete", 53: "escape", 117: "forward_delete", 115: "home", 119: "end",
  116: "page_up", 121: "page_down", 123: "left", 124: "right", 125: "down", 126: "up",
  122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
]

// Keys AppKit stores as a character no font draws, by the character's code.
private let unprintableKeys: [UInt32: String] = [
  0x08: "delete", 0x09: "tab", 0x0D: "return", 0x1B: "escape", 0x20: "space", 0x7F: "delete",
  0xF700: "up", 0xF701: "down", 0xF702: "left", 0xF703: "right", 0xF728: "forward_delete", 0xF729: "home", 0xF72B: "end",
  0xF72C: "page_up", 0xF72D: "page_down",
]

// What a menu item's line in the list and its number need, asked for in one call per item.
private let menuItemAttributeNames = [
  kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXValueAttribute,
  kAXEnabledAttribute, kAXChildrenAttribute, "AXMenuItemCmdModifiers", "AXMenuItemCmdChar", "AXMenuItemCmdVirtualKey",
  "AXMenuItemMarkChar",
]

struct MenuCommand {
  let path: [String]
  let element: AXUIElement
  // The item as the menu bar's read found it.
  let attributes: ElementAttributes

  var joinedPath: String { path.joined(separator: " > ") }
  var shortcut: String? { shortcutText(of: element) { _, name in attributes.value(name) } }
  var enabled: Bool { attributes.bool(kAXEnabledAttribute) ?? false }
  var checked: Bool { attributes.string("AXMenuItemMarkChar") != nil }
}

struct MenuBarRead {
  var commands: [MenuCommand] = []
  var truncated = false
}

// `reading` gives an attribute's value; the menu check passes one that throws when the app cannot answer.
func shortcutText(of item: AXUIElement, reading value: (AXUIElement, String) throws -> AnyObject?) rethrows -> String? {
  var key = (try value(item, "AXMenuItemCmdChar") as? String)?.lowercased() ?? ""
  if let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1 {
    if let name = unprintableKeys[scalar.value] {
      key = name
    } else if (0xF704...0xF70F).contains(scalar.value) {
      key = "f\(scalar.value - 0xF703)"
    }
  }
  if key.isEmpty, let code = (try value(item, "AXMenuItemCmdVirtualKey") as? NSNumber)?.intValue { key = namedKeys[code] ?? "" }
  guard !key.isEmpty else { return nil }
  let modifiers = (try value(item, "AXMenuItemCmdModifiers") as? NSNumber)?.intValue ?? 0
  var parts: [String] = []
  if modifiers & controlBit != 0 { parts.append("ctrl") }
  if modifiers & optionBit != 0 { parts.append("alt") }
  if modifiers & shiftBit != 0 { parts.append("shift") }
  if modifiers & noCommandBit == 0 { parts.append("cmd") }
  return (parts + [key]).joined(separator: "+")
}

// Every command in the app's menu bar, depth first, without opening a menu: items AppKit fills only while a menu
// is open (Open Recent, some Window lists) can be missing, and those the app validates on opening can show a
// stale enabled state. `topMenu` reads only the menu bar's menus with that title, when there is one. The Apple menu and
// the Services submenu are the same in every app, so they are read only when `everything` asks for them.
func menuCommands(app: AppIdentity, topMenu: String? = nil, everything: Bool = false) throws -> MenuBarRead {
  let application = try applicationElement(app)
  let read = readAttribute(application, kAXMenuBarAttribute)
  guard case .value(let value) = read, let bar = cfCast(value, to: AXUIElement.self, typeID: AXUIElementGetTypeID()) else {
    try requireNotTurnedAway(read, isTrusted: AXIsProcessTrusted())
    throw HelperError(code: "window_not_found", message: "\(app.name) has no menu bar.")
  }
  return menuCommands(bar: bar, topMenu: topMenu, everything: everything, reader: MenuReader(appName: app.name, seconds: listSeconds)) {
    ElementAttributes(of: $0, names: menuItemAttributeNames)
  }
}

// AppKit's own table gives the title of the Services menu in every language, since the app and Backstage can run in
// different ones.
private let servicesTitles: Set<String> = {
  guard let appKit = Bundle(identifier: "com.apple.AppKit") else { return ["Services"] }
  return Set(["Services"] + appKit.localizations.map {
    appKit.localizedString(forKey: "Services", value: nil, table: "Services", localizations: [.init(identifier: $0)])
  })
}()

func menuCommands(bar: AXUIElement, topMenu: String?, everything: Bool = false, reader: MenuReader,
                  attributesOf: (AXUIElement) -> ElementAttributes) -> MenuBarRead {
  var read = MenuBarRead()
  func walk(_ menus: [AXUIElement], path: [String], depth: Int) throws {
    guard depth < maxDepth else {
      read.truncated = true
      return
    }
    for menu in menus {
      for item in try reader.elements(menu) {
        guard !read.truncated, Date() < reader.deadline else {
          read.truncated = true
          return
        }
        let attributes = attributesOf(item)
        guard !attributes.appStoppedAnswering else {
          read.truncated = true
          return
        }
        let itemReader = reader.answering(from: attributes, of: item)
        // Separators have no title. A title the app failed to return could hide a second match.
        guard let title = try itemReader.string(item, kAXTitleAttribute) else { continue }
        let itemPath = path + [title]
        let kids = try itemReader.elements(item)
        let submenu = try kids.contains { try itemReader.string($0, kAXRoleAttribute) == kAXMenuRole }
        if submenu {
          if !everything, servicesTitles.contains(title) { continue }
          try walk(kids, path: itemPath, depth: depth + 1)
        } else {
          read.commands.append(MenuCommand(path: itemPath, element: item, attributes: attributes))
        }
      }
    }
  }
  do {
    let tops = try reader.elements(bar).dropFirst(everything ? 0 : 1).map { (element: $0, title: try reader.string($0, kAXTitleAttribute) ?? "") }
    let titled = topMenu.map { wanted in tops.filter { normalized($0.title) == wanted } } ?? []
    for top in titled.isEmpty ? tops : titled {
      guard !read.truncated else { break }
      try walk(reader.elements(top.element), path: [top.title], depth: 1)
    }
  } catch {
    read.truncated = true
  }
  return read
}

// Nil when the app does not say, which is no evidence that the mark came or went.
func isChecked(_ mark: AttributeRead) -> Bool? {
  switch mark {
  case .value(let value): (value as? String).map { !$0.isEmpty } ?? false
  case .absent: false
  case .unreadable: nil
  }
}

private func checked(_ item: AXUIElement) -> Bool? { isChecked(readAttribute(item, "AXMenuItemMarkChar")) }

func appIsActive(_ app: AppIdentity) -> Bool {
  onMain { NSRunningApplication(processIdentifier: app.pid)?.isActive ?? false }
}

private func appIsHidden(_ app: AppIdentity) -> Bool { onMain { NSRunningApplication(processIdentifier: app.pid)?.isHidden ?? false } }

private let menuUpdateSeconds = 0.3

// Whether the command can run. Those of the current document or selection, such as Save, are on only while the app has a key
// window, which one in the background has not until its front window is made the key one inside it.
private func isEnabled(_ command: MenuCommand, in app: AppIdentity) throws -> Bool {
  let isOn = { boolAttribute(command.element, kAXEnabledAttribute) }
  if isOn() { return true }
  let application = AXUIElementCreateApplication(app.pid)
  guard !appIsActive(app), let window = elementAttribute(application, kAXMainWindowAttribute) ?? windows(of: application).first, let number = windowNumber(of: window), ShownForRequest.showForKeyWindow(app) else { return false }
  // An app that is busy with something else drops the records.
  for _ in 0..<3 where !isOn() {
    _ = try makeKeyInApp(window: number, app: app, try beginEffect())
    let deadline = Date().addingTimeInterval(menuUpdateSeconds)
    while !isOn(), Date() < deadline { sleep(seconds: 0.02) }
  }
  return isOn()
}

// A menu command goes to the app's main window, so the one asked for has to be that first; otherwise the command would work on
// another document than the one named. Returns whether it still is the main one, to be asked right before the command runs.
private func requireMainWindow(_ params: JSON, app: AppIdentity) throws -> () -> Bool {
  guard params["window"] != nil else { return { true } }
  // Accessibility tells no windows then, nor which is the main one; it may be one on another Space, which no list shows.
  if isScreenLocked() {
    throw HelperError(code: "screen_locked", message: "Which of \(app.name)'s windows a menu command goes to cannot be told while the screen is locked, so it did not run. Without window it goes to the main one.")
  }
  let application = AXUIElementCreateApplication(app.pid)
  let window = try selectWindow(application, params: params)
  let isMain = {
    // An app that names no main window has only the one it shows.
    guard let main = elementAttribute(application, kAXMainWindowAttribute) else { return windows(of: application).count == 1 }
    return CFEqual(main, window)
  }
  if isMain() { return isMain }
  if !appIsActive(app), let number = windowNumber(of: window), ShownForRequest.showForKeyWindow(app) {
    // An app that is busy with something else drops the records.
    for _ in 0..<3 where !isMain() {
      _ = try makeKeyInApp(window: number, app: app, insteadOfAnother: true, try beginEffect())
      let deadline = Date().addingTimeInterval(menuUpdateSeconds)
      while !isMain(), Date() < deadline { sleep(seconds: 0.02) }
    }
    if !isMain(), try makeMain(window, app: app) { sleep(seconds: 0.05) }
  }
  guard isMain() else {
    let main = elementAttribute(application, kAXMainWindowAttribute).flatMap { stringAttribute($0, kAXTitleAttribute) }
    throw HelperError(code: "action_failed", message: "A menu command goes to the app's main window" + (main.map { ", which is \"\(clamped($0))\"" } ?? "") + ", and the one asked for could not become it, so the command did not run. Without window it goes to the main one.")
  }
  // AppKit renames the commands for the new document a moment later: within 0.1 s, measured after two quick changes.
  sleep(seconds: menuUpdateSeconds)
  return isMain
}

private func normalized(_ text: String) -> String {
  text.lowercased().replacingOccurrences(of: "...", with: "…").trimmingCharacters(in: .whitespaces)
}

// The one command a path or a shortcut names. A path can leave out its menus when the last title is unique.
func resolveCommand(_ all: [MenuCommand], params: JSON) throws -> MenuCommand {
  let matches: [MenuCommand]
  let asked: String
  if let path = params["menu"] as? String {
    asked = path
    let wanted = path.split(separator: ">", omittingEmptySubsequences: false).map { normalized(String($0)) }
    guard !wanted.isEmpty, !wanted.contains("") else {
      throw HelperError(code: "invalid_request", message: "menu names no command. Give a path such as File > Export…, or the last title alone.")
    }
    matches = all.filter { command in
      let titles = command.path.map(normalized)
      return titles.count >= wanted.count && Array(titles.suffix(wanted.count)) == wanted
    }
  } else if let key = params["shortcut"] as? String {
    asked = key
    let wanted = try KeyCombination.parse(key)
    matches = try all.filter { command in
      let shortcut = try shortcutText(of: command.element) { _, name in
        if case .unreadable = command.attributes.read(name) {
          throw HelperError(code: "timeout", message: "A menu shortcut could not be read, so the command did not run. Give its path instead.")
        }
        return command.attributes.value(name)
      }
      // A shortcut text the parser cannot read matches no key.
      return shortcut.flatMap { try? KeyCombination.parse($0) } == wanted
    }
  } else {
    throw HelperError(code: "invalid_request", message: "Give menu (a path such as File > Export…) or shortcut (such as cmd+shift+s).")
  }
  if matches.count == 1 { return matches[0] }
  if matches.isEmpty {
    // Whole words in common, so "Log Out" does not suggest "Zoom Out" for its "out" alone when better ones exist.
    let words = Set(asked.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 })
    let titleWords = { (command: MenuCommand) in Set(command.joinedPath.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
    let close = all.map { ($0, words.intersection(titleWords($0)).count) }.filter { $0.1 > 0 && $0.1 * 2 >= words.count }
      .sorted { $0.1 > $1.1 }.prefix(5).map { $0.0.joinedPath }
    throw HelperError(code: "not_found", message: "No menu command matches \(asked)." + (close.isEmpty ? " describe_app lists them." : " Closest: \(close.joined(separator: "; ")).") )
  }
  throw HelperError(code: "ambiguous", message: "\(matches.count) commands match \(asked): \(matches.prefix(8).map(\.joinedPath).joined(separator: "; ")). Give more of the path.")
}

// Read again just before pressing, so a command disabled since the list is refused rather than pressed in vain.
func runMenuCommand(app: AppIdentity, params: JSON, beforeRunning check: () throws -> Void) throws -> JSON {
  // A path that starts with a menu's title is looked for in that menu alone, which reads less.
  let path = (params["menu"] as? String)?.split(separator: ">").map { normalized(String($0)) }
  let topMenu = (path?.count ?? 0) > 1 ? path?.first : nil
  func find(everything: Bool) throws -> MenuCommand {
    let read = try menuCommands(app: app, topMenu: topMenu, everything: everything)
    // A path or shortcut that looks unique in part of the menus may not be; the command runs only from all of them.
    guard !read.truncated else {
      throw HelperError(code: "timeout", message: "\(app.name)'s menus could not be read in full, so the command did not run. Try the full path, such as File > Export…, to narrow the search, or press an element number from get_window_state with menu_bar.")
    }
    return try resolveCommand(read.commands, params: params)
  }
  // First of all, since a command's title and what it does may depend on the document.
  if params["window"] != nil { try check() }
  let isStillMain = try requireMainWindow(params, app: app)
  let command: MenuCommand
  do {
    command = try find(everything: false)
  } catch let error as HelperError where error.code == "not_found" {
    // It may be one of the commands every app has, in the Apple menu or under Services.
    command = try find(everything: true)
  }
  try check()
  guard try isEnabled(command, in: app) else { throw HelperError(code: "disabled", message: "\(command.joinedPath) is disabled now." + (appIsHidden(app) ? " The app is hidden, where commands on the current document stay off. Show it behind the user's windows with set_window, state: shown." : "")) }
  // The app may have gone on to another document since, by itself or through the user, or renamed the command as it came on.
  try check()
  if let title = stringAttribute(command.element, kAXTitleAttribute), title != command.path.last {
    throw HelperError(code: "not_found", message: "\(command.joinedPath) says \"\(clamped(title))\" now, so it did not run.")
  }
  guard isStillMain() else {
    throw HelperError(code: "action_failed", message: "Another window of \(app.name) became the main one meanwhile, so \(command.joinedPath) did not run.")
  }
  return try run(command)
}

// The command a shortcut belongs to, run while the app is in the background; nil when the keys are to be sent instead:
// the app is in front, no menu shows the shortcut, or its command is disabled.
func runShortcut(_ key: KeyCombination, app: AppIdentity, beforeRunning check: () throws -> Void) throws -> JSON? {
  guard key.isShortcut, !appIsActive(app) else { return nil }
  // try?: without a menu bar, or one command with the shortcut, the keys are all there is.
  // A menu read only in part could hide a second command with the same shortcut.
  let read = try? menuCommands(app: app)
  guard let read, !read.truncated else { return nil }
  // try?: see above.
  let command = try? resolveCommand(read.commands, params: ["shortcut": key.text])
  guard let command else { return nil }
  try check()
  guard try isEnabled(command, in: app) else { return nil }
  return try run(command)
}

private func run(_ command: MenuCommand) throws -> JSON {
  let before = checked(command.element)
  let outcome = try performAXAction(command.element, kAXPressAction)
  var result = try pressReply(outcome, "running \(command.joinedPath)", ["path": command.joinedPath, "delivery": "accessibility"])
  // A toggle shows its new state in its checkmark; for other commands the state report below is the evidence.
  sleep(seconds: 0.15)
  if let before, let after = checked(command.element), after != before {
    result["checked"] = after
    if outcome == .success { result["verified"] = true }
  }
  return result
}
