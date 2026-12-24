// The page of the trial in WebKit, as Safari, Mail and Tauri apps show theirs.

import AppKit
import WebKit

@MainActor final class Trial: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
  private let resources = Bundle.main.bundleURL.deletingLastPathComponent()
  private var window: NSWindow?

  func log(_ event: String, _ detail: String = "") {
    let url = resources.appendingPathComponent("trial.jsonl")
    // Strings always serialize, and the runner reports what is missing from the log.
    guard var line = try? JSONSerialization.data(withJSONObject: ["event": event, "detail": detail]) else { return }
    line.append(0x0A)
    // The first event finds no file yet and creates it.
    if let file = try? FileHandle(forWritingTo: url) {
      file.seekToEndOfFile()
      file.write(line)
      file.closeFile()
    } else {
      // The runner reports what is missing from the log.
      try? line.write(to: url)
    }
  }

  func applicationDidFinishLaunching(_: Notification) {
    let main = NSMenu(), item = NSMenuItem(), menu = NSMenu(title: "Trial")
    menu.addItem(withTitle: "Run Command", action: #selector(command), keyEquivalent: "").target = self
    item.submenu = menu
    let first = NSMenuItem()
    first.submenu = NSMenu()
    first.submenu?.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    main.items = [first, item]
    NSApp.mainMenu = main

    let settings = WKWebViewConfiguration()
    settings.userContentController.add(self, name: "trial")
    let script = "window.trial = {log: (event, detail) => window.webkit.messageHandlers.trial.postMessage({event, detail})}"
    settings.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 700), configuration: settings)
    let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "Backstage WebKit Trial"
    window.contentView = view
    window.setFrameTopLeftPoint(NSPoint(x: 200, y: (NSScreen.main?.frame.maxY ?? 900) - 150))
    window.isReleasedWhenClosed = false
    window.orderBack(nil)
    self.window = window
    if let page = Bundle.main.url(forResource: "page", withExtension: "html") { view.loadFileURL(page, allowingReadAccessTo: page) }
  }

  func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let entry = message.body as? [String: Any] else { return }
    log(entry["event"] as? String ?? "", entry["detail"].map { "\($0)" } ?? "")
  }

  func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
  @objc func command() { log("menu") }
}

let trial = Trial()
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = trial
NSApplication.shared.run()
