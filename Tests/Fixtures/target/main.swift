// A small app for live tests. It logs what actually happened to it as JSON lines, so a test can check
// the effect instead of trusting what the driver reports.

import AppKit

// Beside the app when it is started without one, as Backstage starts it.
let logPath = CommandLine.arguments.count > 1 ? CommandLine.arguments.last!
  : Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("fixture.jsonl").path

func log(_ event: String, _ detail: String = "") {
  let entry: [String: Any] = [
    "event": event, "detail": detail, "active": NSApp.isActive, "key_window": NSApp.keyWindow?.title ?? "",
  ]
  // A dictionary of strings always serializes.
  guard var data = try? JSONSerialization.data(withJSONObject: entry) else { return }
  data.append(0x0a)
  if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
  guard let handle = FileHandle(forWritingAtPath: logPath) else { return }
  // The fixture's log is read by the live test, which reports what is missing from it.
  _ = try? handle.seekToEnd()
  // The fixture's log is read by the live test, which reports what is missing from it.
  try? handle.write(contentsOf: data)
  // Writes are not buffered, so a failed close loses nothing.
  try? handle.close()
}

// Has no accessibility actions, so only real mouse events reach it.
final class RawClickView: NSView {
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { log("raw_click", modifiers(event)) }
  override func rightMouseDown(with event: NSEvent) { log("raw_right_click", modifiers(event)) }
  override func otherMouseDown(with event: NSEvent) { log("raw_middle_click", modifiers(event)) }
  private func modifiers(_ event: NSEvent) -> String {
    let names: [(NSEvent.ModifierFlags, String)] = [(.command, "cmd"), (.shift, "shift"), (.option, "alt"), (.control, "ctrl")]
    return names.filter { event.modifierFlags.contains($0.0) }.map(\.1).joined(separator: "+")
  }
  override func keyDown(with event: NSEvent) { log("raw_key", event.charactersIgnoringModifiers ?? "") }
  override func scrollWheel(with event: NSEvent) { log("raw_scroll") }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemTeal.setFill()
    bounds.fill()
    // Only drawn, so it is found in the picture of the window or not at all.
    ("Canvas" as NSString).draw(at: NSPoint(x: 12, y: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black])
  }
}

// Items on the right of the menu bar, one with a menu and one with a popover, only with --menu-bar, which also adds menu buttons to the second window.
final class MenuBarItems: NSObject {
  private let menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let popoverItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let popover = NSPopover()
  private let menuInPopover = NSPopUpButton(frame: .zero, pullsDown: true)

  override init() {
    super.init()
    menuItem.button?.title = "Fixture Menu"
    menuItem.menu = NSMenu()
    menuItem.menu?.addItem(withTitle: "Fixture Command", action: #selector(ranCommand), keyEquivalent: "").target = self
    popoverItem.button?.title = "Fixture Popover"
    popoverItem.button?.target = self
    popoverItem.button?.action = #selector(togglePopover)
    menuInPopover.addItems(withTitles: ["More In Popover", "More Command"])
    popover.behavior = .transient
    popover.contentViewController = NSViewController()
    popover.contentViewController?.view = NSStackView(views: [NSButton(title: "In Popover", target: self, action: #selector(pressedInPopover)), menuInPopover])
  }

  @objc func ranCommand() { log("status_command") }
  @objc func pressedInPopover() { log("popover_press") }
  @objc func togglePopover() {
    guard let button = popoverItem.button else { return }
    // While it fades away it still counts as shown.
    log(popover.isShown ? "popover_closed" : "popover_opened")
    if popover.isShown { popover.performClose(nil) } else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
  }
}

final class Controller: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
  var menuBarItems: MenuBarItems?
  var windows: [NSWindow] = []
  var presses = 0
  let pressLabel = NSTextField(labelWithString: "presses: 0")
  let field = NSTextField(string: "")
  let secure = NSSecureTextField(string: "")
  let slider = NSSlider(value: 10, minValue: 0, maxValue: 100, target: nil, action: nil)
  let otherField = NSTextField(string: "")
  let result = NSButton(title: "Take Result", target: nil, action: nil)

  func applicationDidFinishLaunching(_ notification: Notification) {
    if CommandLine.arguments.contains("--menu-bar") { menuBarItems = MenuBarItems() }
    let bar = NSMenu(), document = NSMenu(title: "Fixture Document")
    document.addItem(withTitle: "Keep Document", action: #selector(keepDocument), keyEquivalent: "").target = self
    // One item that says and does something else for each window, as Mute and Unmute do.
    document.addItem(withTitle: "Mute Main", action: #selector(muteDocument), keyEquivalent: "").target = self
    for menu in [NSMenu(title: "Test Fixture"), document] { bar.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu }
    NSApp.mainMenu = bar
    let main = NSWindow(contentRect: NSRect(x: 200, y: 300, width: 420, height: 520), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    main.title = "Fixture Main"
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

    let press = NSButton(title: "Press Me", target: self, action: #selector(pressed))
    let sheet = NSButton(title: "Open Sheet", target: self, action: #selector(openSheet))
    let modal = NSButton(title: "Open Modal", target: self, action: #selector(openModal))
    field.placeholderString = "Plain"
    field.delegate = self
    field.identifier = NSUserInterfaceItemIdentifier("plain-field")
    secure.placeholderString = "Secret"
    slider.target = self
    slider.action = #selector(sliderMoved)

    let raw = RawClickView()
    raw.setAccessibilityElement(false)
    raw.translatesAutoresizingMaskIntoConstraints = false
    raw.widthAnchor.constraint(equalToConstant: 120).isActive = true
    raw.heightAnchor.constraint(equalToConstant: 60).isActive = true

    let scroll = NSScrollView(frame: .zero)
    scroll.hasVerticalScroller = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.heightAnchor.constraint(equalToConstant: 80).isActive = true
    scroll.widthAnchor.constraint(equalToConstant: 380).isActive = true
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 2000))
    text.string = (1...200).map { "line \($0)" }.joined(separator: "\n")
    text.isEditable = false
    scroll.documentView = text
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

    // A control that shows only a while after the press that asks for it, and three that share one title.
    let later = NSButton(title: "Load Later", target: self, action: #selector(loadLater))
    result.target = self
    result.action = #selector(tookResult)
    result.isHidden = true
    let rows = NSStackView(views: ["Alpha", "Beta", "Gamma"].map { name in
      let remove = NSButton(title: "Remove", target: self, action: #selector(removed))
      remove.identifier = NSUserInterfaceItemIdentifier("remove-\(name.lowercased())")
      return NSStackView(views: [NSTextField(labelWithString: name), remove])
    })

    for view in [press, pressLabel, field, secure, slider, sheet, modal, raw, scroll, later, result, rows] as [NSView] { stack.addArrangedSubview(view) }
    main.contentView = stack

    let second = NSWindow(contentRect: NSRect(x: 660, y: 300, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    second.title = "Fixture Other"
    otherField.placeholderString = "Other"
    otherField.delegate = self
    let secondStack = NSStackView(views: [otherField] + (menuBarItems == nil ? [] : menuButtons()))
    secondStack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    second.contentView = secondStack
    // On whatever Space the person switches to meanwhile; macOS gives out no elements of windows on another one.
    for window in [main, second] { window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary] }
    // Not a text field: on macOS 27.3 one that has the focus as the app starts can bring up an empty AutoFill panel over
    // the windows of every app.
    main.initialFirstResponder = raw
    second.initialFirstResponder = secondStack
    windows = [main, second]
    // Behind everything, so a test covers nothing the person at the Mac looks at. The main window is window 0 for the driver.
    for window in windows { window.alphaValue = 0 }
    main.orderBack(nil)
    second.orderBack(nil)
    // A starting app's windows come right behind the front one, whatever it asked for.
    // On macOS 27.3 the main one comes to the very front some 0.2 s later, or 0.5 s on a busy Mac, so they show nothing
    // until that is over.
    for delay in stride(from: 0, through: 1, by: 0.05) {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        main.orderBack(nil)
        second.orderBack(nil)
      }
    }
    main.contentView?.layoutSubtreeIfNeeded()
    let center = raw.convert(NSPoint(x: raw.bounds.midX, y: raw.bounds.midY), to: nil)
    // After the last of these, so no test mistakes them for Backstage putting the windows back.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
      for window in [main, second] { window.alphaValue = 1 }
      log("ready", "\(Int(center.x)),\(Int(main.frame.height - center.y))")
    }
  }

  // Two menu buttons: one has a menu, and one opens a sheet and only from the key window, like the one that adds an alarm in
  // Clock.
  private func menuButtons() -> [NSView] {
    let menu = NSPopUpButton(frame: .zero, pullsDown: true)
    menu.addItems(withTitles: ["Fixture Actions", "Fixture Action"])
    menu.item(at: 1)?.target = self
    menu.item(at: 1)?.action = #selector(ranAction)
    let sheet = NSButton(title: "Add Fixture", target: self, action: #selector(addFixture))
    sheet.setAccessibilityRole(.menuButton)
    return [menu, sheet]
  }
  // What a document's command works on.
  @objc func keepDocument() { log("kept", NSApp.mainWindow?.title ?? "") }
  @objc func muteDocument(_ item: NSMenuItem) { log("muted", item.title) }
  @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(muteDocument) { item.title = NSApp.mainWindow?.title == "Fixture Other" ? "Mute Other" : "Mute Main" }
    return true
  }
  @objc func ranAction() { log("button_command") }
  @objc func addFixture() {
    log("add_fixture", windows[1].isKeyWindow ? "key" : "not key")
    guard windows[1].isKeyWindow else { return }
    let alert = NSAlert()
    alert.messageText = "Fixture Addition"
    alert.beginSheetModal(for: windows[1])
  }

  @objc func pressed() {
    presses += 1
    pressLabel.stringValue = "presses: \(presses)"
    log("press", String(presses))
  }

  @objc func scrolled(_ notification: Notification) {
    guard let clip = notification.object as? NSClipView else { return }
    log("scrolled", String(Int(clip.bounds.origin.y)))
  }

  @objc func loadLater() {
    log("load_later")
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [result] in
      result.isHidden = false
      log("result_shown")
    }
  }

  @objc func tookResult() { log("result_taken") }

  @objc func removed(_ sender: NSButton) { log("removed", sender.identifier?.rawValue ?? "") }

  @objc func sliderMoved() { log("slider", String(slider.doubleValue)) }

  func controlTextDidChange(_ notification: Notification) {
    guard let control = notification.object as? NSTextField else { return }
    log(control === otherField ? "other_text" : "text", control.stringValue)
  }

  @objc func openSheet() {
    let alert = NSAlert()
    alert.messageText = "Fixture Sheet"
    alert.addButton(withTitle: "Close Sheet")
    alert.beginSheetModal(for: windows[0]) { _ in log("sheet_closed") }
    log("sheet_opened")
  }

  // A modal loop blocks the accessibility call that opened it.
  @objc func openModal() {
    log("modal_opened")
    let alert = NSAlert()
    alert.messageText = "Fixture Modal"
    alert.addButton(withTitle: "Close Modal")
    alert.runModal()
    log("modal_closed")
  }
}

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.regular)
app.run()
