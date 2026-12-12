// The menu bar item, off by default: Backstage's state, the agents connected now, the approved apps, and a way
// to open the window. Opening the menu never brings the app forward; only Open Backstage does.

import AppKit

private let menuAppLimit = 10
private let menuIconSize: CGFloat = 16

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
    var missing: [String] = []
    if !AXIsProcessTrusted() { missing.append(ControlTexts.accessibility) }
    let status = missing.isEmpty ? ControlTexts.ready : ControlTexts.needs(missing.joined(separator: " and "))
    menu.addItem(entry(status, symbol: missing.isEmpty ? "checkmark.circle" : "exclamationmark.triangle",
                       action: missing.isEmpty ? nil : #selector(openSetup)))
    let clients = connectedClients()
    menu.addItem(entry(clients.isEmpty ? ControlTexts.noAgents : ControlTexts.connected(clients), symbol: "person.2", action: nil))

    menu.addItem(.separator())
    if Preferences.allowsEveryApp {
      menu.addItem(entry(ControlTexts.everything, symbol: "square.grid.2x2", action: #selector(openApps)))
    } else {
      addSelectedApps(to: menu)
    }
    menu.addItem(.separator())
    menu.addItem(entry(ControlTexts.openBackstage, symbol: nil, action: #selector(openWindow)))
  }

  private func addSelectedApps(to menu: NSMenu) {
    menu.addItem(.sectionHeader(title: ControlTexts.appsHeading))
    let apps = approvedApps()
    for row in apps.prefix(menuAppLimit) {
      let app = entry(row.name, symbol: nil, action: #selector(openApps))
      if let icon = appIcon(path: nil, bundleIdentifier: row.bundleId)?.copy() as? NSImage {
        icon.size = NSSize(width: menuIconSize, height: menuIconSize)
        app.image = icon
      }
      menu.addItem(app)
    }
    if apps.isEmpty { menu.addItem(entry(ControlTexts.noApps, symbol: nil, action: nil)) }
    if apps.count > menuAppLimit { menu.addItem(entry(ControlTexts.andMore(apps.count - menuAppLimit), symbol: nil, action: #selector(openApps))) }

  }

  private func entry(_ title: String, symbol: String?, action: Selector?) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = action == nil ? nil : self
    item.isEnabled = action != nil
    if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
  }

  @objc private func openSetup() { showControlWindow(tab: .setup) }
  @objc private func openApps() { showControlWindow(tab: .apps) }
  @objc private func openWindow() { showControlWindow() }
}
