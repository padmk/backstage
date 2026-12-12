// The window people open themselves: the apps agents may use, the settings with the macOS permissions, and recent
// decisions. The sidebar selects the workspace in the same window.

import AppKit
import SwiftUI
import HelperLink

enum ControlTab: String, CaseIterable, Identifiable {
  case apps, setup, activity
  var id: String { rawValue }

  var title: String {
    switch self {
    case .apps: ControlTexts.appsTab
    case .setup: ControlTexts.setupTab
    case .activity: ControlTexts.activityTab
    }
  }

  var symbol: String {
    switch self {
    case .apps: "square.grid.2x2"
    case .setup: "slider.horizontal.3"
    case .activity: "clock.arrow.circlepath"
    }
  }
}

let controlWindowWidth: CGFloat = 880
let controlWindowHeight: CGFloat = 680

@MainActor final class ControlSelection: ObservableObject {
  @Published var tab: ControlTab {
    didSet { Preferences.lastTab = tab.rawValue }
  }

  init(_ tab: ControlTab) { self.tab = tab }
}

func openPrivacyPane(_ pane: String) {
  if let url = URL(string: Product.privacyPaneURL(pane)) { NSWorkspace.shared.open(url) }
}

// MARK: The window

// After a restart the user asked for, the window opens again in front, in the process that replaces this one.
// A restart they did not ask for, such as after an update, leaves the window closed: bringing it back would
// open the app a second time, which macOS treats as the user reopening it and brings to the front.
private func scheduleReopen() {
  let script = Process()
  script.executableURL = URL(fileURLWithPath: "/bin/sh")
  script.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
  // Without the script the app is not reopened at once; the next client starts it.
  try? script.run()
}

func restartApp() {
  scheduleReopen()
  unlink(Configuration.socketPath)
  exit(0)
}

@MainActor private final class ControlWindowCloser: NSObject, NSWindowDelegate {
  func windowWillClose(_ notification: Notification) {
    // Back to having no Dock icon, as the background helper it also is.
    DispatchQueue.main.async {
      controlWindow = nil
      controlSelection = nil
      NSApp.setActivationPolicy(.accessory)
    }
  }
}

@MainActor private let closer = ControlWindowCloser()
@MainActor private var controlWindow: NSWindow?
@MainActor private var controlSelection: ControlSelection?

var isControlWindowOpen: Bool { onMain { controlWindow != nil } }

// Standard keys for a window with a Dock icon. Quitting closes the window, because the app also serves agents.
@MainActor private func controlMenu() -> NSMenu {
  let bar = NSMenu()
  let appItem = NSMenuItem()
  let appMenu = NSMenu()
  appMenu.addItem(withTitle: "Quit", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "q")
  appMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
  appItem.submenu = appMenu
  bar.addItem(appItem)
  let editItem = NSMenuItem()
  let editMenu = NSMenu(title: "Edit")
  editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
  editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
  editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
  editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
  editItem.submenu = editMenu
  bar.addItem(editItem)
  return bar
}

// Ignores every mouse and key event the helper itself posted, so an agent cannot change the list or the
// settings by clicking or typing into this window, whatever is in front.
private final class OwnInputIgnoringWindow: NSWindow {
  override func sendEvent(_ event: NSEvent) {
    if event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return }
    super.sendEvent(event)
  }
}

// The window comes up with a request while the user works in another app, so the first click on a button acts
// instead of only bringing the window forward. Clicks the helper posts itself are still ignored by the window.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// The sidebar extends under the native traffic lights. Its controls start below the drag area.
@MainActor private func makeControlWindow(content: NSView) -> NSWindow {
  let window = OwnInputIgnoringWindow(
    contentRect: NSRect(x: 0, y: 0, width: controlWindowWidth, height: controlWindowHeight),
    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
    backing: .buffered, defer: false)
  window.title = Configuration.appName
  window.titleVisibility = .hidden
  window.titlebarAppearsTransparent = true
  window.titlebarSeparatorStyle = .none
  window.isMovableByWindowBackground = true
  window.contentMinSize = NSSize(width: 780, height: 480)
  window.contentView = content
  return window
}

// The tab is the one asked for, or the last one chosen; Setup while Accessibility is missing.
@MainActor func showControlWindow(tab: ControlTab? = nil) {
  NSApp.setActivationPolicy(.regular)
  NSApp.mainMenu = controlMenu()
  let missing = !AXIsProcessTrusted()
  let chosen = tab ?? (missing ? .setup : Preferences.lastTab.flatMap(ControlTab.init(rawValue:)) ?? .apps)
  if let window = controlWindow, let selection = controlSelection {
    selection.tab = chosen
    window.makeKeyAndOrderFront(nil)
  } else {
    let selection = ControlSelection(chosen)
    let model = ControlModel()
    let window = makeControlWindow(content: FirstClickHostingView(rootView: ControlView(model: model, selection: selection)))
    window.isReleasedWhenClosed = false
    window.delegate = closer
    window.center()
    controlWindow = window
    controlSelection = selection
    window.makeKeyAndOrderFront(nil)
  }
  // The one place this app comes forward, because the user opened it.
  NSApp.activate(ignoringOtherApps: true)
}
