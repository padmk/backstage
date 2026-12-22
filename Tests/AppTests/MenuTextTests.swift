// How menus, shortcuts and an app's own actions read as text.

import AppKit
import ApplicationServices
import Testing
@testable import App

@Suite struct MenuTextTests {
  private func shortcut(_ attributes: [String: AnyObject]) -> String? {
    shortcutText(of: AXUIElementCreateApplication(getpid())) { _, name in attributes[name] }
  }

  @Test func keysNoFontDrawsAreNamed() throws {
    let expected: [(String, String)] = [("\u{F700}", "up"), ("\u{F703}", "right"), ("\u{F704}", "f1"), ("\u{F70F}", "f12"), ("\u{8}", "delete"), ("\r", "return"), ("S", "s")]
    for (character, name) in expected {
      let text = try #require(shortcut(["AXMenuItemCmdChar": character as NSString]))
      #expect(text == "cmd+\(name)")
      #expect(try KeyCombination.parse(text).key == name)
    }
    #expect(shortcut(["AXMenuItemCmdVirtualKey": 123 as NSNumber, "AXMenuItemCmdModifiers": 4 as NSNumber]) == "ctrl+cmd+left")
    #expect(shortcut([:]) == nil)
  }

  @Test func submenusNameTheirTitleOnce() {
    let items = [["File", "New"], ["File", "Share", "Mail"], ["File", "Places", "0"], ["File", "Places", "1"], ["File", "Places", "More", "2"],
                 ["File", "Places"], ["File", "Places"], ["File", "Close"]].map { CardItem(path: $0, marks: $0.last == "New" ? " cmd+n" : "") }
    #expect(menuText(items[...], at: 1) == "New cmd+n; Share > Mail; Places > [0; 1; More > 2]; Places; Places; Close")
  }

  @Test func ownActionsReadAsTheirName() {
    #expect(shownAction("Name:Copy\nTarget:0x0\nSelector:(null)") == "Copy")
    #expect(shownAction("AXPress") == "Press")
    #expect(shownAction("Zoom in") == "Zoom in")
  }
}

// What a plan's arguments alone show to be wrong stops it before its first step.
@Suite struct PlanCheckTests {
  @Test(arguments: [
    ("invalid_request", ["tool": "set_window", "layout": "center", "state": "hidden"]), ("invalid_request", ["tool": "set_window"]),
    ("invalid_request", ["tool": "close", "quit": true, "window": 0]), ("invalid_key", ["tool": "press_key", "key": "hyper+s"]),
    ("invalid_key", ["tool": "press_key", "key": "no_such_key"]), ("invalid_key", ["tool": "press", "shortcut": "hyper+s"]),
    ("invalid_request", ["tool": "type_text", "text": "two\nlines"]), ("invalid_request", ["tool": "set_window", "frame": [String: Int]()]),
    ("invalid_arguments", ["tool": "run_operation", "operation": "trash"]), ("unknown_operation", ["tool": "run_operation", "operation": "explode"]),
  ] as [(String, [String: any Sendable])])
  func aBadLateStepStopsThePlanFirst(code: String, step: [String: any Sendable]) {
    let connection = Connection(descriptor: -1)
    defer { connection.close() }
    let steps: [JSON] = [["tool": "launch_app", "app": "com.example.not-installed"], step]
    let error = helperError(code) { try runActions(params: ["app": "Finder", "steps": steps], session: AgentSession(), connection: connection) }
    #expect(error?.message.hasPrefix("Step 2") == true)
  }
}

@Suite struct SecureFieldTests {
  @Test func aTextFieldOfUnknownKindCountsAsSecure() {
    let secure = "AXSecureTextField" as NSString
    #expect(isSecureField(role: kAXTextFieldRole, subrole: .value(secure)))
    #expect(isSecureField(role: kAXTextFieldRole, subrole: .unreadable(.failure)))
    #expect(isSecureField(role: nil, subrole: .unreadable(.cannotComplete)))
    #expect(isSecureField(role: "AXUnknown", subrole: .unreadable(.cannotComplete)))
    #expect(!isSecureField(role: kAXTextFieldRole, subrole: .absent))
    #expect(!isSecureField(role: kAXButtonRole, subrole: .unreadable(.failure)))
  }

  @Test func itsValueStaysOutOfTheTree() {
    let field = AXUIElementCreateApplication(getpid())
    let tree = renderTree(roots: [field], pid: getpid(), table: ElementTable(), maxElements: 10, shownToAgent: true) { _ in
      ElementAttributes(values: [kAXRoleAttribute: kAXTextFieldRole as NSString, kAXValueAttribute: "hunter2" as NSString], unreadable: [kAXSubroleAttribute: .failure])
    }
    #expect(tree.lines.count == 1 && tree.lines[0].contains("secure"))
    #expect(!tree.lines.joined().contains("hunter2"))
    #expect(tree.nodes.allSatisfy { !$0.texts.contains("hunter2") })
  }
}
