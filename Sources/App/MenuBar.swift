// The menu bar item, off by default: what agents are doing now, or that Backstage is ready, and a way to open the window. Opening the menu never brings the app forward; only Open Backstage does.

import AppKit
import HelperLink

@MainActor final class MenuBarItem: NSObject, NSMenuDelegate {
  static let shared = MenuBarItem()
  private var item: NSStatusItem?

  // Shows or removes the item to match the setting; only the installed copy shows one.
  func update() {
    onMain {
      let wanted = Preferences.isInstalledCopy && Preferences.showsMenuBarItem
      if wanted, item == nil {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = Configuration.appName
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
          guard let context = NSGraphicsContext.current?.cgContext else { return false }
          context.translateBy(x: -3, y: -3)
          context.scaleBy(x: 0.245, y: 0.245)
          context.addPath(Horizon.pointer.cgPath)
          context.fillPath()
          context.fillEllipse(in: CGRect(x: 60, y: 17, width: 23, height: 23))
          return true
        }
        image.accessibilityDescription = Configuration.appName
        image.isTemplate = true
        item.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
      } else if !wanted, let item {
        NSStatusBar.system.removeStatusItem(item)
        self.item = nil
      }
    }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let now = Headline(accessibility: AXIsProcessTrusted(), needsConfirmation: !OpenAccess.isConfirmed(in: Configuration.directories),
                       use: LiveActivity.current, clients: connectedClients())
    menu.addItem(entry(now.title, symbol: now.needsAccessibility ? "exclamationmark.triangle" : now.working ? "cursorarrow.motionlines" : "checkmark.circle",
                       action: now.needsAccessibility ? #selector(openSettings) : nil))
    if let detail = now.detail { menu.addItem(entry(detail, symbol: nil, action: nil)) }
    menu.addItem(.separator())
    menu.addItem(entry(ControlTexts.openBackstage, symbol: nil, action: #selector(openWindow)))
  }

  private func entry(_ title: String, symbol: String?, action: Selector?) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = action == nil ? nil : self
    item.isEnabled = action != nil
    if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
  }

  @objc private func openSettings() { showControlWindow(tab: .settings) }
  @objc private func openWindow() { showControlWindow() }
}
