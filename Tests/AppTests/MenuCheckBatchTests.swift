// The menu check of a tree's elements, answered from the tree's batched read.

import ApplicationServices
import Testing

@testable import App

// A tree's read already holds what the check of an element's actions needs: the check answers from it without asking
// the app again, and what the read could not get still makes it refuse.
@Suite struct BatchedMenuCheckTests {
  @Test func answersFromTheReadAndRefusesWhatItCouldNotGet() {
    let menus = FakeMenus()
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, "AXHasPopup": true as NSNumber])
    let read: [String: AnyObject] = [kAXRoleAttribute: kAXButtonRole as NSString, kAXEnabledAttribute: true as NSNumber,
                                     "AXHasPopup": false as NSNumber, kAXChildrenAttribute: [] as NSArray]
    // The app would now answer that the button opens a menu; the read said it does not, and the read counts.
    let reader = MenuReader(appName: "Example", copy: menus.copy).answering(from: ElementAttributes(values: read), of: button)
    #expect(visibleActions(["AXPress"], element: button, role: kAXButtonRole, reader: reader) == ["AXPress"])
    // Another element is still asked of the app.
    #expect(throws: Never.self) { try #expect(reader.bool(menus.element(["AXHasPopup": true as NSNumber]), "AXHasPopup")) }

    menus.set(button, "AXHasPopup", false as NSNumber)
    let unreadable = ElementAttributes(values: read.filter { $0.key != "AXHasPopup" }, unreadable: ["AXHasPopup": .cannotComplete])
    let failing = MenuReader(appName: "Example", copy: menus.copy).answering(from: unreadable, of: button)
    #expect(visibleActions(["AXPress", kAXCancelAction], element: button, role: kAXButtonRole, reader: failing) == [kAXCancelAction])
  }

  @Test func aFailedTitleReadIsNotASeparator() {
    let menus = FakeMenus()
    let app = menus.app()
    let reader = MenuReader(appName: "Example", copy: menus.copy)
    func read(_ attributes: ElementAttributes) -> MenuBarRead {
      menuCommands(bar: app.bar, topMenu: "file", reader: reader) { _ in attributes }
    }
    #expect(read(ElementAttributes(values: [:], unreadable: [kAXTitleAttribute: .cannotComplete])).truncated)
    let separator = read(ElementAttributes(values: [kAXTitleAttribute: "" as NSString]))
    #expect(!separator.truncated && separator.commands.isEmpty)
    let save = ElementAttributes(values: [kAXTitleAttribute: "Save" as NSString])
    #expect(read(save).commands.map(\.joinedPath) == ["File > Save"])
    menus.set(app.appTop, kAXTitleAttribute, .unreadable(.failure))
    #expect(read(save).truncated)
  }

  @Test func commandsEveryAppHasAreReadOnlyWhenAskedFor() {
    let menus = FakeMenus()
    let app = menus.app()
    let reader = MenuReader(appName: "Example", copy: menus.copy)
    func paths(everything: Bool) -> [String] {
      menuCommands(bar: app.bar, topMenu: nil, everything: everything, reader: reader) { element in
        ElementAttributes(values: [kAXTitleAttribute: menus.copy(element, kAXTitleAttribute)].compactMapValues { if case .value(let value) = $0 { value } else { nil } })
      }.commands.map(\.joinedPath)
    }
    let own = paths(everything: false), all = paths(everything: true)
    #expect(own.contains("Example > Settings > Share > Share Settings"))
    #expect(!own.contains { $0.hasPrefix("Apple") || $0.contains("Services") })
    #expect(all.contains("Apple > Lock Screen") && all.contains("Example > Services > Make Sticky"))
  }

  @Test func unreadableShortcutMayHideAnotherMatch() throws {
    let menus = FakeMenus()
    let save = ElementAttributes(values: ["AXMenuItemCmdChar": "s" as NSString])
    let unknown = ElementAttributes(values: [:], unreadable: ["AXMenuItemCmdChar": .failure])
    let commands = [
      MenuCommand(path: ["File", "Save"], element: menus.element(), attributes: save),
      MenuCommand(path: ["Other"], element: menus.element(), attributes: unknown),
    ]
    do {
      _ = try resolveCommand(commands, params: ["shortcut": "cmd+s"])
      Issue.record("Ran a shortcut with an unreadable candidate")
    } catch let error as HelperError {
      #expect(error.code == "timeout")
    }
    let noKey = ElementAttributes(values: [:], unreadable: ["AXMenuItemCmdModifiers": .failure])
    let other = MenuCommand(path: ["Other"], element: menus.element(), attributes: noKey)
    #expect(try resolveCommand([commands[0], other], params: ["shortcut": "cmd+s"]).joinedPath == "File > Save")
    #expect(try resolveCommand(commands, params: ["menu": "File > Save"]).joinedPath == "File > Save")
  }
}
