// The controls of the trial in AppKit and SwiftUI, with what only a Mac app has: a menu bar item, a table, a toolbar, an
// outline, a popover, open and save panels, and windows that are minimized or on another Space. Logs beside the app.

import AppKit
import SwiftUI

let logPath = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("trial.jsonl").path

func log(_ event: String, _ detail: String = "") {
  // Strings always serialize, and the runner reports what is missing from the log.
  guard let data = try? JSONSerialization.data(withJSONObject: ["event": event, "detail": detail]) else { return }
  if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
  guard let handle = FileHandle(forWritingAtPath: logPath) else { return }
  handle.seekToEndOfFile()
  handle.write(data + Data([0x0a]))
  handle.closeFile()
}

final class Canvas: NSView {
  override func mouseDown(with event: NSEvent) { log("canvas") }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemTeal.setFill()
    bounds.fill()
    ("Drawing" as NSString).draw(at: NSPoint(x: 12, y: 14), withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black])
  }
}

struct Form: View {
  @State private var presses = 0
  @State private var plain = ""
  @State private var secret = ""
  @State private var notes = "first line\nsecond line"
  @State private var agree = false
  @State private var option = "A"
  @State private var colour = "Red"
  @State private var volume = 10.0
  @State private var hasResult = false
  @State private var isOpen = false
  @State private var tab = "First"
  @State private var row: Int?

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Button("Press Me") { presses += 1; log("press", "\(presses)") }
        Text("presses: \(presses)")
        Button("Load Later") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { hasResult = true } }
        if hasResult { Button("Take Result") { log("result") } }
      }
      LabeledContent("Plain") { TextField("Plain", text: $plain).onSubmit { log("enter", plain) } }.onChange(of: plain) { log("plain", plain) }
      LabeledContent("Secret") { SecureField("Secret", text: $secret) }.onChange(of: secret) { log("secret", secret) }
      LabeledContent("Notes") { TextEditor(text: $notes).frame(height: 50) }.onChange(of: notes) { log("notes", notes) }
      HStack {
        Toggle("Agree", isOn: $agree).onChange(of: agree) { log("agree", "\(agree)") }
        Picker("Option", selection: $option) { Text("Option A").tag("A"); Text("Option B").tag("B") }.pickerStyle(.radioGroup).onChange(of: option) { log("option", option) }
      }
      HStack {
        Picker("Colour", selection: $colour) { ForEach(["Red", "Green", "Blue"], id: \.self) { Text($0) } }.onChange(of: colour) { log("colour", colour) }
        Slider(value: $volume, in: 0...100) { Text("Volume") }.onChange(of: volume) { log("volume", "\(Int(volume))") }
      }
      HStack { ForEach(["Alpha", "Beta", "Gamma"], id: \.self) { name in HStack { Text(name); Button("Remove") { log("removed", name) } } } }
      Button("Open Dialog") { isOpen = true; log("dialog", "open") }
        .sheet(isPresented: $isOpen) { VStack { Text("Trial Dialog"); Button("Close Dialog") { isOpen = false; log("dialog", "closed") } }.padding(30) }
      TabView(selection: $tab) {
        Text("Inside First").tabItem { Text("First") }.tag("First")
        Button("Inside Second") { log("second") }.tabItem { Text("Second") }.tag("Second")
      }.frame(height: 70)
      List(1...60, id: \.self, selection: $row) { Text("Row \($0)") }.frame(height: 90).onChange(of: row) { log("row", "\(row ?? 0)") }
    }.padding().frame(width: 560)
  }
}

struct AwayForm: View {
  @State private var text = ""

  var body: some View {
    VStack {
      Button("Press Away") { log("away_pressed", "\(NSApp.windows.first { $0.title == "Trial Away" }?.isOnActiveSpace == true)") }
      LabeledContent("Far") { TextField("Far", text: $text) }.onChange(of: text) { log("far", text) }
    }.padding().frame(width: 260)
  }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
  var windows: [NSWindow] = []
  var item: NSStatusItem?
  let popover = NSPopover()
  let table = NSTableView()
  let told = NSTextField(labelWithString: "Nothing yet")

  func window(_ title: String, _ view: NSView, x: CGFloat, hides: Bool = true) -> NSWindow {
    let made = NSWindow(contentRect: NSRect(x: x, y: 260, width: 560, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    made.title = title
    made.contentView = view
    made.isReleasedWhenClosed = false
    // With “Prefer tabs” set to always, macOS would make a tab of it, which is no window of its own.
    made.tabbingMode = .disallowed
    made.setContentSize(view.fittingSize)
    windows.append(made)
    return made
  }

  func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let bar = NSMenu()
    for (title, items) in [("Backstage Native Trial", [("Quit", #selector(NSApplication.terminate(_:)), "q")]),
                           ("Trial", [("Run Command", #selector(command), "r"), ("Save Trial…", #selector(save), "s"), ("Keep Document", #selector(keep), "k")])] as [(String, [(String, Selector, String)])] {
      let menu = NSMenu(title: title), holder = NSMenuItem()
      for (name, action, key) in items { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
      holder.submenu = menu
      bar.addItem(holder)
    }
    NSApp.mainMenu = bar

    table.addTableColumn(NSTableColumn(identifier: .init("Name")))
    table.addTableColumn(NSTableColumn(identifier: .init("Size")))
    table.tableColumns[0].title = "Name"
    table.tableColumns[1].title = "Size"
    table.dataSource = self
    table.delegate = self
    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    let canvas = Canvas()
    let combo = NSComboBox()
    combo.addItems(withObjectValues: ["One", "Two"])
    combo.setAccessibilityLabel("Number")
    let date = NSDatePicker()
    date.dateValue = Date(timeIntervalSince1970: 0)
    date.setAccessibilityLabel("Day")
    let views = NSStackView(views: [
      button("Tell Later", #selector(tellLater)), told, button("Open Later", #selector(openLater)), button("Show Popover", #selector(showPopover)), button("Open Trial…", #selector(open)), button("Save Trial…", #selector(save)), button("Go On", #selector(goOn)),
      combo, date, NSSearchField(), scroll, canvas,
    ])
    views.orientation = .vertical
    views.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
    for (view, height) in [(scroll, 120), (canvas, 50)] as [(NSView, CGFloat)] {
      view.widthAnchor.constraint(equalToConstant: 300).isActive = true
      view.heightAnchor.constraint(equalToConstant: height).isActive = true
    }
    popover.contentViewController = NSViewController()
    popover.contentViewController?.view = NSStackView(views: [button("Inside Popover", #selector(insidePopover))])

    let form = window("Trial Form", NSHostingView(rootView: Form()), x: 200)
    let other = window("Trial AppKit", views, x: 800)
    let away = window("Trial Away", NSHostingView(rootView: AwayForm()), x: 1200)
    let small = window("Trial Minimized", NSStackView(views: [button("Press Small", #selector(pressSmall))]), x: 1300)
    for shown in [away, small, other, form] { shown.orderBack(nil) }
    small.miniaturize(nil)
    moveToAnotherSpace(away)

    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    status.button?.title = "BT"
    status.button?.setAccessibilityLabel("Backstage Trial Item")
    let menu = NSMenu()
    menu.addItem(withTitle: "Status Command", action: #selector(statusCommand), keyEquivalent: "").target = self
    status.menu = menu
    item = status
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
      log("away_shows", "\(away.isOnActiveSpace)")
      log("form", "\(form.windowNumber)")
      log("ready")
    }
  }

  // An app may move its own windows; there is no public call for it.
  func moveToAnotherSpace(_ window: NSWindow) {
    typealias Connection = @convention(c) () -> Int32
    typealias Spaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias Move = @convention(c) (Int32, CFArray, UInt64) -> Void
    guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
          let connect = dlsym(library, "SLSMainConnectionID"), let list = dlsym(library, "SLSCopyManagedDisplaySpaces"), let move = dlsym(library, "SLSMoveWindowsToManagedSpace")
    else { return log("away", "no private calls") }
    let connection = unsafeBitCast(connect, to: Connection.self)()
    let displays = unsafeBitCast(list, to: Spaces.self)(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
    for display in displays {
      let current = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
      let spaces = (display["Spaces"] as? [[String: Any]] ?? []).filter { $0["type"] as? Int == 0 }.compactMap { $0["ManagedSpaceID"] as? Int }
      if let other = spaces.first(where: { $0 != current }) {
        unsafeBitCast(move, to: Move.self)(connection, [window.windowNumber] as CFArray, UInt64(other))
        return log("away", "space \(other)")
      }
    }
    log("away", "only one Space")
  }

  func numberOfRows(in tableView: NSTableView) -> Int { 120 }
  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    // Far out of view, so somebody reads all rows.
    if row == 100, column?.identifier.rawValue == "Name" { log("reads_all_rows") }
    return NSTextField(labelWithString: column?.identifier.rawValue == "Name" ? "File \(row + 1)" : "\(row * 10) KB")
  }
  func tableViewSelectionDidChange(_ notification: Notification) { log("file", "\(table.selectedRow + 1)") }

  @objc func command() { log("menu") }
  @objc func keep() { log("kept") }
  // Like the commands of a document, it is on only while the app has a key window.
  func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(keep) || NSApp.keyWindow != nil }
  @objc func statusCommand() { log("status") }
  @objc func pressSmall(_ sender: NSButton) { log("small_pressed", "\(sender.window?.isMiniaturized == true)") }
  @objc func tellLater() { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.told.stringValue = "Told At Last" } }
  // Gone again afterwards, so it stands in nobody's way.
  @objc func openLater() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
      let later = self.window("Trial Later", NSStackView(views: [NSTextField(labelWithString: "Came Later")]), x: 1000)
      later.orderBack(nil)
      DispatchQueue.main.asyncAfter(deadline: .now() + 4) { later.orderOut(nil) }
    }
  }
  // Another command from the first click on.
  @objc func goOn(_ sender: NSButton) { log("went", sender.title); sender.title = "Pay" }
  @objc func insidePopover() { log("popover"); popover.close() }
  @objc func showPopover(_ sender: NSButton) { popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY) }
  @objc func save() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "trial"
    panel.beginSheetModal(for: windows[1]) { log("saved", $0 == .OK ? panel.url?.path ?? "" : "cancelled") }
  }
  @objc func open() {
    let panel = NSOpenPanel()
    panel.beginSheetModal(for: windows[1]) { log("opened", $0 == .OK ? panel.url?.path ?? "" : "cancelled") }
  }
}

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.regular)
app.run()
