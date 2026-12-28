// Key combinations and the controls that open a menu: parsing, what a press, click or key may act on, and run_actions
// naming every step before any runs.

@testable import App
import ApplicationServices
import Foundation
import Testing

private func parse(_ text: String) throws -> KeyCombination { try KeyCombination.parse(text) }

private func code<Result>(of call: () throws -> Result) -> String? {
  do {
    _ = try call()
    return nil
  } catch let error as HelperError {
    return error.code
  } catch {
    return "\(error)"
  }
}

@Suite struct KeyCombinationTests {
  @Test func readsModifierAliasesAsTheSameModifiers() throws {
    #expect(try parse("command+option+control+shift+s") == parse("cmd+alt+ctrl+shift+s"))
    #expect(try parse("super+s") == parse("cmd+s"))
    #expect(try parse("cmd+shift+s").text == "shift+cmd+s")
  }

  @Test func takesATrailingPlusAsTheKey() throws {
    let plus = try parse("cmd++")
    #expect(plus.key == "+")
    #expect(plus.modifiers == [.cmd])
    #expect(try parse("+") == KeyCombination(modifiers: [], key: "+"))
    #expect(try parse("ctrl+alt++").modifiers == [.ctrl, .alt])
  }

  @Test func spellsKeysOneWay() throws {
    #expect(try parse("page_up") == parse("pageup"))
    #expect(try parse("cmd+enter") == parse("cmd+return"))
    #expect(try parse("ALT+CMD+ESC") == parse("alt+cmd+escape"))
  }

  // Every layout has + or *, on some of them behind shift.
  @Test func findsCharactersBehindShift() {
    for key in ["+", "*", "?", "a", "return"] { #expect(physicalKey(named: key) != nil) }
    #expect(physicalKey(named: "nonsense") == nil)
  }

  @Test func refusesUnknownModifiersAndMissingKeys() {
    #expect(code { try parse("hyper+s") } == "invalid_key")
    #expect(code { try parse("cmd++s") } == "invalid_key")
    #expect(code { try parse("") } == "invalid_key")
  }

  @Test func onlyCommandOrControlMakesAShortcut() throws {
    #expect(try parse("cmd+s").isShortcut)
    #expect(try parse("ctrl+a").isShortcut)
    #expect(try !parse("shift+tab").isShortcut)
    #expect(try !parse("return").isShortcut)
  }
}

@Suite struct ScrollStepTests {
  @Test func onePageMovesByTheVisibleShare() throws {
    let step = try #require(scrollBarPageStep(visible: 500, content: 2500))
    #expect(abs(step - 0.25) < 1e-9)
    #expect(abs(scrollPosition(from: 0, step: step, pages: 1) - 0.25) < 1e-9)
    let long = try #require(scrollBarPageStep(visible: 100, content: 10100))
    #expect(abs(scrollPosition(from: 0.5, step: long, pages: 1) - 0.51) < 1e-9)
  }

  @Test func staysWithinTheRange() throws {
    let step = try #require(scrollBarPageStep(visible: 500, content: 1000))
    #expect(scrollPosition(from: 0.5, step: step, pages: 3) == 1)
    #expect(scrollPosition(from: 0.5, step: step, pages: -3) == 0)
  }

  @Test func aScrollBarReportsOnlyAMoveItReadsBack() {
    #expect(scrollBarReport(from: 0.2, wanted: 0.45, now: 0.45)["verified"] as? Bool == true)
    #expect(scrollBarReport(from: 0.2, wanted: 0.45, now: 0.2)["verified"] as? Bool == false)
    #expect(scrollBarReport(from: 0.2, wanted: 0.45, now: nil)["verified"] as? Bool == false)
    #expect(scrollBarReport(from: 0.9995, wanted: 1, now: 0.9995)["verified"] as? Bool == false)
    #expect(scrollBarReport(from: 0.0005, wanted: 0, now: 0.0006)["verified"] as? Bool == false)
    #expect(scrollBarReport(from: 0.0005, wanted: 0, now: 0)["verified"] as? Bool == true)
    let atEnd = scrollBarReport(from: 1, wanted: 1, now: 1)
    #expect(atEnd["verified"] as? Bool == false)
    #expect(atEnd["note"] != nil)
  }

  // Pages already scrolled stay scrolled, so a refusal after the first is no plain failure.
  @Test func aPageRefusedAfterOthersWentThroughIsUnknown() {
    var calls = 0
    let refuseThird = { () -> AXError in
      calls += 1
      return calls == 3 ? .failure : .success
    }
    helperError("outcome_unknown") { try scrollByPages(5, page: refuseThird) }
    #expect(calls == 3)
    helperError("action_failed") { try scrollByPages(5) { .failure } }
    #expect(throws: Never.self) { try scrollByPages(2) { .success } }
  }

  @Test func hasNoStepWhenNothingCanScroll() {
    #expect(scrollBarPageStep(visible: 500, content: 500) == nil)
    #expect(scrollBarPageStep(visible: 0, content: 500) == nil)
  }
}

@Suite struct RunActionsTests {
  // A first step that would fail and be reported, so a list checked step by step would answer instead of refusing.
  @Test func refusesAnUnknownStepBeforeRunningAny() throws {
    let steps: [JSON] = [["tool": "press", "element": 999_999], ["tool": "launch_rockets"]]
    let (connection, close) = try testConnection()
    defer { close() }
    do {
      _ = try runActions(params: ["app": "app.example.none", "steps": steps], session: AgentSession(), connection: connection)
      Issue.record("The steps ran.")
    } catch let error as HelperError {
      #expect(error.code == "invalid_request")
      #expect(error.message.hasPrefix("Step 2"))
    } catch {
      Issue.record("\(error)")
    }
  }
}

// Menus the check reads through a stand-in for Accessibility: each element is an application element of a process
// id no process has, which the stand-in answers for, so an app that does not answer can be played without one.
final class FakeMenus {
  private var nextPid: pid_t = 900_000
  private var answers: [pid_t: [String: AttributeRead]] = [:]
  // One read that takes this long, to play an app that answers slowly.
  var slowRead: (element: AXUIElement, name: String, seconds: TimeInterval)?

  func element(_ values: [String: AnyObject] = [:]) -> AXUIElement {
    nextPid += 1
    let element = AXUIElementCreateApplication(nextPid)
    answers[nextPid] = values.mapValues(AttributeRead.value)
    return element
  }

  func set(_ element: AXUIElement, _ name: String, _ read: AttributeRead) {
    answers[pid(element), default: [:]][name] = read
  }

  func set(_ element: AXUIElement, _ name: String, _ value: AnyObject) { set(element, name, .value(value)) }

  var copy: MenuReader.Copy {
    { [self] element, name in
      if let slowRead, CFEqual(slowRead.element, element), slowRead.name == name { Thread.sleep(forTimeInterval: slowRead.seconds) }
      return answers[pid(element)]?[name] ?? .absent
    }
  }

  private func pid(_ element: AXUIElement) -> pid_t {
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    return pid
  }

  // An app with a menu bar of the Apple menu, the app menu with a Services submenu holding one service with
  // shift+cmd+Y, and a File menu with Save (cmd+S).
  struct App {
    let application: AXUIElement
    let bar: AXUIElement
    let appleTop: AXUIElement
    let appTop: AXUIElement
    let servicesItem: AXUIElement
    let settings: AXUIElement
    let audio: AXUIElement
    let service: AXUIElement
    let save: AXUIElement
    let fileTop: AXUIElement
    let lockScreen: AXUIElement
  }

  func app() -> App {
    let application = element([kAXRoleAttribute: kAXApplicationRole as NSString])
    let bar = element([kAXRoleAttribute: kAXMenuBarRole as NSString, kAXParentAttribute: application])
    func top(_ title: String) -> AXUIElement {
      element([kAXRoleAttribute: kAXMenuBarItemRole as NSString, kAXTitleAttribute: title as NSString, kAXParentAttribute: bar])
    }
    func menu(in parent: AXUIElement, _ items: [AXUIElement]) {
      let list = element([kAXRoleAttribute: kAXMenuRole as NSString, kAXParentAttribute: parent, kAXChildrenAttribute: items as NSArray])
      set(parent, kAXChildrenAttribute, [list] as NSArray)
      for item in items { set(item, kAXParentAttribute, list) }
    }
    func item(_ title: String, key: String? = nil, modifiers: Int = 0) -> AXUIElement {
      var values: [String: AnyObject] = [kAXRoleAttribute: kAXMenuItemRole as NSString, kAXTitleAttribute: title as NSString]
      if let key {
        values["AXMenuItemCmdChar"] = key as NSString
        values["AXMenuItemCmdModifiers"] = modifiers as NSNumber
      }
      return element(values)
    }
    let appleTop = top("Apple"), appTop = top("Example"), fileTop = top("File")
    set(bar, kAXChildrenAttribute, [appleTop, appTop, fileTop] as NSArray)
    set(application, kAXMenuBarAttribute, bar)
    let lockScreen = item("Lock Screen", key: "q", modifiers: 4)
    menu(in: appleTop, [item("About This Mac"), lockScreen])
    let servicesItem = item("Services")
    let settings = item("Settings"), audio = item("Audio…", key: ",")
    let nested = item("Share")
    menu(in: appTop, [item("About Example"), settings, servicesItem, item("Quit Example", key: "q")])
    menu(in: settings, [audio, nested])
    menu(in: nested, [item("Share Settings", key: "j")])
    let service = item("Make Sticky", key: "y", modifiers: 1)
    menu(in: servicesItem, [service])
    let save = item("Save", key: "s")
    menu(in: fileTop, [save])
    return App(application: application, bar: bar, appleTop: appleTop, appTop: appTop, servicesItem: servicesItem,
               settings: settings, audio: audio, service: service, save: save,
               fileTop: fileTop, lockScreen: lockScreen)
  }
}

// What the check answers for a key: nil when it lets the key go, otherwise the error's code.
private func keyCheck(_ text: String, _ menus: FakeMenus, _ app: FakeMenus.App, seconds: TimeInterval = 2) throws -> String? {
  let combination = try parse(text)
  return code { try requireNoMenuKey(combination, application: app.application, reader: MenuReader(appName: "Example", seconds: seconds, copy: menus.copy)) }
}

@Suite struct UnreadableMenuTests {
  // The commands in the menus are for agents too, so their shortcuts pass whatever menu they belong to.
  @Test func shortcutsPassWithoutReadingTheMenus() throws {
    let menus = FakeMenus()
    let app = menus.app()
    menus.set(app.application, kAXMenuBarAttribute, .unreadable(.cannotComplete))
    for text in ["shift+cmd+y", "cmd+s", "ctrl+cmd+q", "return"] { #expect(try keyCheck(text, menus, app) == nil, "\(text)") }
  }

  // One slow answer can outlast the deadline although it started in time.
  @Test func aReadThatEndsPastTheDeadlineRefuses() throws {
    let menus = FakeMenus()
    let app = menus.app()
    menus.set(app.application, kAXFocusedUIElementAttribute, menus.element([kAXRoleAttribute: kAXButtonRole as NSString]))
    #expect(try keyCheck("return", menus, app, seconds: 0.2) == nil)
    menus.slowRead = (app.application, kAXFocusedUIElementAttribute, 0.3)
    #expect(try keyCheck("return", menus, app, seconds: 0.2) == "timeout")
  }

  @Test func textWithASpaceIsRefusedWhileAMenuIsOpenOrMayBe() throws {
    let menus = FakeMenus()
    let app = menus.app()
    let check = { code { try requireNoMenuShown(by: app.application, reader: MenuReader(appName: "Example", copy: menus.copy)) } }
    #expect(check() == nil)
    menus.set(app.appTop, kAXSelectedAttribute, kCFBooleanTrue)
    #expect(check() == "not_allowed")
    menus.set(app.appTop, kAXSelectedAttribute, .unreadable(.failure))
    #expect(check() == "action_failed")
    menus.set(app.application, kAXChildrenAttribute, .unreadable(.cannotComplete))
    #expect(check() == "timeout")
  }

  // An app that cannot tell whether a control opens a menu is taken at its role; Logic Pro's controls are such.
  @Test func whatTheAppCannotTellCountsAsNoMenu() {
    let menus = FakeMenus()
    let app = menus.app()
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString])
    for name in ["AXHasPopup", "AXPopupValue", kAXEnabledAttribute, kAXChildrenAttribute, kAXParentAttribute] {
      menus.set(button, name, .unreadable(.failure))
    }
    #expect(code { try requireNoMenuOpener(button, reader: MenuReader(appName: "Example", copy: menus.copy)) } == nil)
    #expect(code { try requireNoMenuOpener(app.service, reader: MenuReader(appName: "Example", copy: menus.copy)) } == nil)
  }
}

@Suite struct MenuOpenerTests {
  @Test func ordinaryControlsWorkWithLabelsInDocumentsSheetsAndWindows() throws {
    let menus = FakeMenus()
    let app = menus.app()
    for role in ["AXWebArea", kAXSheetRole, kAXWindowRole] {
      let container = menus.element([kAXRoleAttribute: role as NSString, kAXParentAttribute: app.application])
      for kind in [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole] {
        let button = menus.element([kAXRoleAttribute: kind as NSString, kAXParentAttribute: container,
                                    kAXExpandedAttribute: false as NSNumber, kAXEnabledAttribute: true as NSNumber])
        let labels = ["Apply", "selection"].map { title in
          menus.element([kAXRoleAttribute: kAXStaticTextRole as NSString, kAXTitleAttribute: title as NSString, kAXParentAttribute: button])
        }
        menus.set(button, kAXChildrenAttribute, labels as NSArray)
        #expect(check(button, menus, app) == nil)
        #expect(check(labels[0], menus, app) == nil)
        #expect(visibleActions(["AXPress", "AXShowMenu"], element: button, role: kind,
                               reader: MenuReader(appName: "Example", copy: menus.copy)) == ["AXPress"])
        for action in ["AXPress", "Press", nil] {
          #expect(try backgroundPressAction(button, name: action, available: ["AXPress", "AXShowMenu"], reader: MenuReader(appName: "Example", copy: menus.copy)) == "AXPress")
        }
      }
    }
  }

  @Test func fileChooserWithAGroupedLabelAllowsPressAndClickButStillChecksItsParent() throws {
    let menus = FakeMenus()
    let app = menus.app()
    let reader = MenuReader(appName: "Example", copy: menus.copy)
    let sheet = menus.element([kAXRoleAttribute: kAXSheetRole as NSString, kAXParentAttribute: app.application])
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, kAXParentAttribute: sheet,
                                kAXFocusedAttribute: true as NSNumber, kAXExpandedAttribute: false as NSNumber])
    let group = menus.element([kAXRoleAttribute: kAXGroupRole as NSString, kAXParentAttribute: button])
    let label = menus.element([kAXRoleAttribute: kAXStaticTextRole as NSString, kAXParentAttribute: group])
    let value = menus.element([kAXRoleAttribute: kAXStaticTextRole as NSString, kAXParentAttribute: button])
    menus.set(group, kAXChildrenAttribute, [label] as NSArray)
    menus.set(button, kAXChildrenAttribute, [group, value] as NSArray)
    for kind in ["false", "dialog", "menu"] {
      menus.set(button, "AXHasPopup", (kind != "false") as NSNumber)
      menus.set(button, "AXPopupValue", kind as NSString)
      let blocked = kind == "menu"
      #expect(visibleActions(["AXPress"], element: button, role: kAXButtonRole, reader: reader).isEmpty == blocked)
      for target in [button, label, value] {
        #expect(check(target, menus, app) == (blocked ? "menu_requires_user" : nil))
      }
    }
  }

  @Test func onlyAConfirmedWindowInteriorCanOverrideASpuriousBarHit() {
    let screen = Display(id: 1, name: "Left", frame: CGRect(x: -1600, y: 0, width: 1600, height: 900),
                         visible: CGRect(x: -1600, y: 40, width: 1600, height: 860), main: false)
    let frame = CGRect(x: -1500, y: 20, width: 440, height: 342)
    let info: [String: Any] = [kCGWindowNumber as String: 10 as NSNumber, kCGWindowOwnerPID as String: 42 as NSNumber,
                               kCGWindowBounds as String: frame.dictionaryRepresentation, kCGWindowLayer as String: 0]
    func allowed(_ point: CGPoint, window: CGWindowID? = 10, pid: pid_t = 42, origin: CGPoint? = nil) -> Bool {
      isWindowPoint(point, target: PointerTarget(window: window, origin: origin ?? frame.origin),
                    pid: pid, screens: [screen], windows: [info])
    }
    let point = CGPoint(x: -1390, y: 353)
    #expect(allowed(point))
    #expect(!allowed(point, window: nil))
    #expect(!allowed(point, window: 12))
    #expect(!allowed(point, pid: 43))
    #expect(!allowed(point, origin: .zero))
    #expect(!allowed(CGPoint(x: -1390, y: 36)))
    #expect(!allowed(CGPoint(x: -500, y: 353)))
    // A window that only shows its edge lies mostly beyond the display.
    let beyond = CGRect(x: -400, y: 800, width: 440, height: 342), below = CGPoint(x: -200, y: 1000)
    var far = info
    far[kCGWindowBounds as String] = beyond.dictionaryRepresentation
    let target = PointerTarget(window: 10, origin: beyond.origin)
    #expect(isWindowPoint(below, target: target, pid: 42, screens: [screen], windows: [far], isPeeking: true))
    #expect(!isWindowPoint(below, target: target, pid: 42, screens: [screen], windows: [far]))
    #expect(!isWindowPoint(CGPoint(x: 100, y: 100), target: target, pid: 42, screens: [screen], windows: [far], isPeeking: true))
  }

  // A background click goes to its window even under another window of the same app, while the hit test answers for
  // the window on top: the covering window is found so the target's own controls are checked instead.
  @Test func findsTheAppsOwnWindowOnTopAtAPoint() {
    func info(_ number: Int, pid: Int = 42, layer: Int = 0, alpha: Double = 1, frame: CGRect) -> [String: Any] {
      [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
       kCGWindowAlpha as String: alpha, kCGWindowBounds as String: frame.dictionaryRepresentation]
    }
    let front = CGRect(x: 0, y: 0, width: 400, height: 300)
    let back = CGRect(x: 200, y: 100, width: 400, height: 300)
    let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
    let listed = [info(5, pid: 7, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000)),
                  info(3, layer: menuLevel, frame: back), info(4, alpha: 0, frame: back),
                  info(1, frame: front), info(2, frame: back)]
    #expect(ownWindowOnTop(listed, at: CGPoint(x: 300, y: 200), pid: 42) == 1)
    #expect(ownWindowOnTop(listed, at: CGPoint(x: 500, y: 350), pid: 42) == 2)
    #expect(ownWindowOnTop(listed, at: CGPoint(x: 900, y: 900), pid: 42) == nil)
    #expect(ownWindowOnTop(listed, at: CGPoint(x: 300, y: 200), pid: 43) == nil)
  }

  @Test func anAcceptedPressDoesNotConfirmAnEffect() throws {
    let accepted = try pressReply(.success, "pressing", ["delivery": "accessibility"])
    #expect(accepted["verified"] as? Bool == false)
    for state: JSON in [["changed": false], ["unknown": true]] {
      #expect(try actionReport(accepted, state: state)["note"] != nil)
      #expect(try actionReport(["verified": true], state: state)["note"] == nil)
    }
    let change = try actionReport(accepted, state: ["changed": true])
    #expect(change["verified"] == nil)
    #expect(change["note"] == nil)
    let failed = try pressReply(.failure, "pressing", [:])
    #expect(code { try actionReport(failed, state: ["changed": false]) } == "outcome_unknown")
    // Without an earlier read nothing can show that the press worked, so the app's error is not a success either.
    #expect(code { try actionReport(failed, state: ["unknown": true, "reason": "Nothing was read before this action."]) } == "outcome_unknown")
    #expect(try actionReport(failed, state: ["changed": true])[appErrorKey] != nil)
  }

  @Test func aValueTheAppChangedIsNeverHiddenByOtherChanges() throws {
    let limited: JSON = ["delivery": "accessibility", "verified": false, "value": "100"]
    let report = try actionReport(limited, state: ["changed": true])
    #expect(report["verified"] as? Bool == false)
    #expect((report["note"] as? String)?.contains("another value") == true)
  }

  @Test func anEmptyMenuPathNamesNoCommand() {
    let only = [MenuCommand(path: ["File", "New"], element: AXUIElementCreateSystemWide(), attributes: ElementAttributes(values: [:]))]
    for path in ["", ">", "File >"] { helperError("invalid_request") { try resolveCommand(only, params: ["menu": path]) } }
  }

  @Test func aMarkThatCannotBeReadIsNotAMissingOne() {
    #expect(isChecked(.value("\u{2713}" as NSString)) == true)
    #expect(isChecked(.absent) == false)
    #expect(isChecked(.unreadable(.cannotComplete)) == nil)
  }

  @Test func aUserWhoCameBackIsNotInterruptedByWhatListAppsSaid() throws {
    let session = AgentSession()
    try requireScreenStillFree(["foreground": true], session: session) { false }
    session.wasToldScreenIsFree = true
    try requireScreenStillFree([:], session: session) { false }
    try requireScreenStillFree(["foreground": true], session: session) { true }
    helperError("user_active") { try requireScreenStillFree(["foreground": true], session: session) { false } }
    // Asked again with the user's consent.
    try requireScreenStillFree(["foreground": true], session: session) { false }
  }

  @Test func anUnconfirmedPointerEventNeedsAVisualCheck() throws {
    let posted: JSON = ["verified": false, "delivery": "pointer_event"]
    for state: JSON in [["changed": false], ["unknown": true]] {
      let report = try actionReport(posted, state: state)
      #expect(report["verified"] as? Bool == false)
      #expect((report["note"] as? String)?.contains("screenshot") == true)
    }
    #expect(try actionReport(posted, state: ["changed": true])["note"] == nil)
    var explained = posted
    explained["note"] = "Specific advice"
    #expect(try actionReport(explained, state: ["changed": false])["note"] as? String == "Specific advice")
  }

  @Test func aWebViewWhereEverythingIsCollapsedStillHasPlainButtons() throws {
    let menus = FakeMenus()
    let app = menus.app()
    let reader = MenuReader(appName: "Example", copy: menus.copy)
    let web = menus.element([kAXRoleAttribute: "AXWebArea" as NSString, kAXParentAttribute: app.application,
                             "AXHasPopup": false as NSNumber, kAXExpandedAttribute: false as NSNumber])
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, kAXParentAttribute: web,
                                kAXEnabledAttribute: true as NSNumber, "AXHasPopup": false as NSNumber, kAXExpandedAttribute: false as NSNumber])
    func press(_ actions: [String]) throws -> String? {
      try backgroundPressAction(button, name: nil, available: actions, reader: reader)
    }
    #expect(try press(["AXPress", "AXScrollToVisible"]) == "AXPress")
    #expect(try press([]) == nil)
    #expect(try press(["AXPress", "AXShowMenu"]) == "AXPress")
    #expect(code { try press(["AXShowMenu"]) } == "menu_requires_user")
    menus.set(button, "AXHasPopup", .absent)
    menus.set(web, kAXExpandedAttribute, .absent)
    menus.set(button, kAXExpandedAttribute, true as NSNumber)
    #expect(try press(["AXPress"]) == "AXPress")
    #expect(check(button, menus, app) == nil)
    menus.set(button, "AXHasPopup", true as NSNumber)
    #expect(code { try press(["AXPress"]) } == "menu_requires_user")
    menus.set(button, "AXHasPopup", false as NSNumber)
    menus.set(button, "AXPopupValue", "menu" as NSString)
    #expect(code { try press(["AXPress"]) } == "menu_requires_user")
    menus.set(button, "AXPopupValue", "false" as NSString)
    #expect(try press(["AXPress"]) == "AXPress")
    let menu = menus.element([kAXRoleAttribute: kAXMenuRole as NSString, kAXParentAttribute: button])
    menus.set(button, kAXChildrenAttribute, [menu] as NSArray)
    #expect(check(button, menus, app) == "menu_requires_user")
    #expect(visibleActions(["AXPress"], element: button, role: kAXButtonRole, reader: reader).isEmpty)
    menus.set(button, kAXChildrenAttribute, .unreadable(.cannotComplete))
    #expect(check(button, menus, app) == "timeout")
  }

  @Test func foregroundSelectionSeparatesPriorInputFromNewActivity() {
    // At 100.0 the user submits a request in another app. Activation starts at 100.5.
    #expect(recentFrontInput(age: 0.5, sinceActivation: nil, now: 100.5))
    #expect(!recentFrontInput(age: 0.75, sinceActivation: 100.5, now: 100.75))
    #expect(!recentFrontInput(age: 1.25, sinceActivation: 100.5, now: 101.25))
    #expect(recentFrontInput(age: 0.125, sinceActivation: 100.5, now: 100.75))
    #expect(recentFrontInput(age: 0.25, sinceActivation: 100.5, now: 101.25))
    #expect(!recentFrontInput(age: PointerActivity.recentSeconds, sinceActivation: nil, now: 103))
  }

  @Test func selectsOnlyOneDirectEnabledPopUpLeaf() throws {
    let menus = FakeMenus()
    let reader = MenuReader(appName: "Example", copy: menus.copy)
    let control = menus.element([kAXRoleAttribute: kAXPopUpButtonRole as NSString])
    #expect(try attachedMenus(control, reader: reader).isEmpty)
    let menu = menus.element([kAXRoleAttribute: kAXMenuRole as NSString, kAXParentAttribute: control])
    let label = menus.element([kAXRoleAttribute: kAXStaticTextRole as NSString])
    menus.set(control, kAXChildrenAttribute, [label, menu] as NSArray)
    #expect(try attachedMenus(control, reader: reader) == [menu])
    let item = menus.element([kAXRoleAttribute: kAXMenuItemRole as NSString, kAXTitleAttribute: "1" as NSString,
                              kAXParentAttribute: menu, kAXEnabledAttribute: true as NSNumber])
    menus.set(menu, kAXChildrenAttribute, [item] as NSArray)
    #expect(try CFEqual(popUpChoice("1", in: menu, reader: reader), item))
    func refused(_ value: String = "1") -> Bool { code { try popUpChoice(value, in: menu, reader: reader) } != nil }
    #expect(refused("10"))
    #expect(refused(""))
    menus.set(menu, kAXChildrenAttribute, [item, item] as NSArray)
    #expect(refused())
    menus.set(menu, kAXChildrenAttribute, [item] as NSArray)
    menus.set(item, kAXEnabledAttribute, false as NSNumber)
    #expect(refused())
    menus.set(item, kAXEnabledAttribute, true as NSNumber)
    menus.set(item, kAXChildrenAttribute, [menus.element()] as NSArray)
    #expect(refused())
    menus.set(item, kAXChildrenAttribute, [] as NSArray)
    menus.set(item, kAXParentAttribute, menus.element())
    #expect(refused())
    menus.set(item, kAXTitleAttribute, 1 as NSNumber)
    #expect(refused())
  }

  @Test func aCommandRunsWhereASubmenuIsRefused() throws {
    let menus = FakeMenus()
    let app = menus.app()
    #expect(check(app.audio, menus, app) == nil)
    #expect(check(app.settings, menus, app) == "menu_requires_user")
    #expect(check(app.lockScreen, menus, app) == nil)
    #expect(check(app.service, menus, app) == nil)
  }

  @Test func checksTheResolvedPressBeforeAnyActionOrClickFallback() throws {
    let menus = FakeMenus()
    let app = menus.app()
    let window = menus.element([kAXRoleAttribute: kAXWindowRole as NSString])
    let header = menus.element([kAXRoleAttribute: "AXLayoutItem" as NSString, kAXParentAttribute: window])
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, kAXParentAttribute: window,
                                kAXEnabledAttribute: false as NSNumber, kAXExpandedAttribute: false as NSNumber])
    func resolve(_ element: AXUIElement, _ name: String?, _ actions: [String]?) throws -> String? {
      try backgroundPressAction(element, name: name, available: actions,
                                reader: MenuReader(appName: "Example", copy: menus.copy))
    }
    for action in ["ShowMenu", "AXShowMenu", nil] {
      #expect(code { try resolve(header, action, ["AXShowMenu"]) } == "menu_requires_user")
    }
    for action in ["Press", "AXPress", nil] {
      #expect(code { try resolve(button, action, ["AXPress"]) } == "disabled")
      #expect(try resolve(app.save, action, ["AXPress", "AXPick"]) == "AXPress")
    }
    #expect(code { try resolve(button, nil, []) } == "disabled")
    #expect(try resolve(app.save, "Pick", ["AXPick"]) == "AXPick")
    #expect(try resolve(app.fileTop, "Cancel", ["AXCancel"]) == "AXCancel")
    let copy = "Name:Copy\nTarget:0x0\nSelector:(null)"
    #expect(try resolve(app.save, "Copy", ["AXPress", copy]) == copy)
    #expect(try resolve(app.save, "Press", ["AXPress", copy]) == "AXPress")
    #expect(try resolve(header, nil, ["AXPress", "AXShowMenu"]) == "AXPress")
    #expect(code { try resolve(header, nil, nil) } == "action_failed")
    #expect(try resolve(header, nil, []) == nil)
  }

  @Test func refusesContextKeysAndConfirmingAFocusedMenuButton() throws {
    let menus = FakeMenus()
    let app = menus.app()
    let button = menus.element([kAXRoleAttribute: kAXMenuButtonRole as NSString, kAXParentAttribute: app.application])
    #expect(try keyCheck("control+enter", menus, app) == "menu_requires_user")
    menus.set(app.application, kAXFocusedUIElementAttribute, button)
    #expect(try keyCheck("space", menus, app) == "menu_requires_user")
    #expect(try keyCheck("return", menus, app) == "menu_requires_user")
    #expect(try keyCheck("escape", menus, app) == nil)
    // The arrows open a list as space does, and do nothing of the kind in anything else.
    for key in ["down", "up", "alt+down"] { #expect(try keyCheck(key, menus, app) == "menu_requires_user") }
    #expect(try keyCheck("cmd+down", menus, app) == nil)
    menus.set(app.application, kAXFocusedUIElementAttribute, menus.element([kAXRoleAttribute: kAXTableRole as NSString, kAXParentAttribute: app.application]))
    #expect(try keyCheck("down", menus, app) == nil)
  }

  // type_text and set_value tell an agent to submit a combo box with return, which commits its text there.
  @Test func returnAndSpaceReachAFocusedComboBox() throws {
    let menus = FakeMenus()
    let app = menus.app()
    let window = menus.element([kAXRoleAttribute: kAXWindowRole as NSString])
    let combo = menus.element([kAXRoleAttribute: kAXComboBoxRole as NSString, kAXParentAttribute: window])
    menus.set(app.application, kAXFocusedUIElementAttribute, combo)
    #expect(try keyCheck("return", menus, app) == nil)
    #expect(try keyCheck("space", menus, app) == nil)
    // A press or click on it can still show its list.
    #expect(check(combo, menus, app) == "menu_requires_user")
  }

  @Test func aRefusedPressDoesNotStartAnEffect() throws {
    let menus = FakeMenus()
    let app = menus.app()
    let connection = Connection(descriptor: -1)
    defer { connection.close() }
    try #require(connection.enqueue(id: "1"))
    connection.begin(generation: 0, id: "1", deadline: nil)
    try withCurrentConnection(connection) {
      #expect(code {
        try backgroundPressAction(app.fileTop, name: nil, available: ["AXPress"],
                                  reader: MenuReader(appName: "Example", copy: menus.copy))
      } == "menu_requires_user")
      #expect(!connection.effectBegan)
      try beginEffect()
      #expect(connection.effectBegan)
      connection.finish(id: "1")
      #expect(!connection.effectBegan)
    }
  }

  @Test func refusesMenuOpenersButAllowsDirectCommands() {
    let menus = FakeMenus()
    let app = menus.app()
    let window = menus.element([kAXRoleAttribute: kAXWindowRole as NSString])
    // The channel strip setting appeared as a disabled, collapsed Button offering only Press.
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, kAXParentAttribute: window,
                                kAXEnabledAttribute: false as NSNumber, kAXExpandedAttribute: false as NSNumber])
    #expect(check(button, menus, app) == "disabled")
    menus.set(button, kAXEnabledAttribute, true as NSNumber)
    #expect(check(button, menus, app) == nil)
    menus.set(button, kAXExpandedAttribute, .unreadable(.cannotComplete))
    #expect(check(button, menus, app) == nil)
    menus.set(button, "AXHasPopup", .unreadable(.cannotComplete))
    #expect(check(button, menus, app) == "timeout")
    for role in [kAXPopUpButtonRole, kAXMenuButtonRole, kAXComboBoxRole] {
      let control = menus.element([kAXRoleAttribute: role as NSString, kAXParentAttribute: window])
      let label = menus.element([kAXRoleAttribute: kAXStaticTextRole as NSString, kAXParentAttribute: control])
      #expect(check(control, menus, app) == "menu_requires_user")
      #expect(check(label, menus, app) == "menu_requires_user")
    }
    #expect(check(app.fileTop, menus, app) == "menu_requires_user")
    #expect(check(app.save, menus, app) == nil)
    let leaf = nested(under: app.fileTop, first: "Export", levels: 2, menus)
    #expect(check(leaf, menus, app) == nil)
    let parent = nested(under: app.fileTop, first: "Export", levels: 1, menus)
    _ = nested(under: parent, first: "PDF", levels: 1, menus)
    #expect(check(parent, menus, app) == "menu_requires_user")
  }

  // A closed list of a page holds its chosen option without a menu around it, and a press of it can open the list.
  @Test func refusesTheChosenOptionOfAClosedList() {
    let menus = FakeMenus()
    let app = menus.app()
    let list = menus.element([kAXRoleAttribute: kAXPopUpButtonRole as NSString, kAXParentAttribute: app.application])
    let chosen = menus.element([kAXRoleAttribute: kAXMenuItemRole as NSString, kAXParentAttribute: list])
    #expect(check(chosen, menus, app) == "menu_requires_user")
    #expect(check(nested(under: list, first: "Green", levels: 1, menus), menus, app) == nil)
  }

  @Test func refusesBackgroundContextClicks() {
    #expect(code { try ClickStyle.parse(button: "right", modifiers: []) } == "menu_requires_user")
    #expect(code { try ClickStyle.parse(button: nil, modifiers: ["control", "shift"]) } == "menu_requires_user")
    #expect(code { try ClickStyle.parse(button: "left", modifiers: ["cmd"]) } == nil)
    #expect(code { try ClickStyle.parse(button: "right", modifiers: [], foreground: true) } == nil)
  }

  private func check(_ element: AXUIElement, _ menus: FakeMenus, _ app: FakeMenus.App) -> String? {
    code { try requireNoMenuOpener(element, reader: MenuReader(appName: "Example", copy: menus.copy)) }
  }

  // A chain of `levels` submenus under `top`, each item opening the next; the last item is returned.
  private func nested(under top: AXUIElement, first title: String, levels: Int, _ menus: FakeMenus) -> AXUIElement {
    var parent = top
    var item = top
    for level in 0..<levels {
      let list = menus.element([kAXRoleAttribute: kAXMenuRole as NSString, kAXParentAttribute: parent])
      item = menus.element([kAXRoleAttribute: kAXMenuItemRole as NSString, kAXTitleAttribute: (level == 0 ? title : "Level \(level)") as NSString,
                            kAXParentAttribute: list])
      menus.set(list, kAXChildrenAttribute, [item] as NSArray)
      menus.set(parent, kAXChildrenAttribute, [list] as NSArray)
      parent = item
    }
    return item
  }

  @Test func allowsItemsAndControlsWhereverTheyAre() {
    let menus = FakeMenus()
    let app = menus.app()
    #expect(check(app.save, menus, app) == nil)
    // A button deep in a window's content.
    let window = menus.element([kAXRoleAttribute: kAXWindowRole as NSString, kAXParentAttribute: app.application])
    var parent = window
    for _ in 0..<60 { parent = menus.element([kAXRoleAttribute: kAXGroupRole as NSString, kAXParentAttribute: parent]) }
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, kAXTitleAttribute: "OK" as NSString, kAXParentAttribute: parent])
    #expect(check(button, menus, app) == nil)
    // An ordinary item of a context menu, which the app holds outside its menu bar.
    let context = menus.element([kAXRoleAttribute: kAXMenuRole as NSString, kAXParentAttribute: app.application])
    let copy = menus.element([kAXRoleAttribute: kAXMenuItemRole as NSString, kAXTitleAttribute: "Copy" as NSString, kAXParentAttribute: context])
    #expect(check(copy, menus, app) == nil)
    // An item of the app's own status menu.
    let extras = menus.element([kAXRoleAttribute: kAXMenuBarRole as NSString, kAXParentAttribute: app.application])
    menus.set(app.application, "AXExtrasMenuBar", extras)
    let status = menus.element([kAXRoleAttribute: kAXMenuBarItemRole as NSString, kAXParentAttribute: extras])
    menus.set(extras, kAXChildrenAttribute, [status] as NSArray)
    let quit = nested(under: status, first: "Quit", levels: 1, menus)
    #expect(check(quit, menus, app) == nil)
  }

  @Test func anItemInTheMenuBarNamesTheWayThatOpensIt() {
    let menus = FakeMenus()
    let app = menus.app()
    let extras = menus.element([kAXRoleAttribute: kAXMenuBarRole as NSString, kAXParentAttribute: app.application])
    let status = menus.element([kAXRoleAttribute: kAXMenuBarItemRole as NSString, kAXSubroleAttribute: "AXMenuExtra" as NSString, kAXParentAttribute: extras])
    func refusal(_ element: AXUIElement) -> HelperError? {
      do {
        try requireNoMenuOpener(element, reader: MenuReader(appName: "Example", copy: menus.copy))
        return nil
      } catch { return error as? HelperError }
    }
    #expect(refusal(status)?.code == "menu_requires_user")
    #expect(refusal(status)?.message.contains("press on the item with foreground: true") == true)
    // No such way for a title of the app's own menus.
    #expect(refusal(app.fileTop)?.code == "menu_requires_user")
    #expect(refusal(app.fileTop)?.message.contains("press on the item") == false)
    // What its popover holds hangs below the item, and is no menu.
    let popover = menus.element([kAXRoleAttribute: kAXPopoverRole as NSString, kAXParentAttribute: status])
    let button = menus.element([kAXRoleAttribute: kAXButtonRole as NSString, kAXParentAttribute: popover])
    #expect(refusal(button) == nil)
  }

  @Test func anOpenedItemClosesWhenTheUserTypesOrTheAgentLeavesIt() {
    func due(isShown: Bool = true, userClicked: Bool = false, usedAt: TimeInterval = 100, lastKeyAt: TimeInterval = 90, now: TimeInterval = 101) -> MenuBarItemEnd? {
      MenuBarItemEnd.due(isShown: isShown, userClicked: userClicked, openedAt: 100, usedAt: usedAt, lastKeyAt: lastKeyAt, now: now)
    }
    #expect(due() == nil)
    #expect(due(isShown: false) == .closed)
    #expect(due(lastKeyAt: 100.5) == .userTyped)
    // A click in it makes it the user's, who then types there.
    #expect(due(userClicked: true, lastKeyAt: 100.5) == .usersOwn)
    #expect(due(usedAt: 100, now: 100 + MenuBarItemEnd.idleSeconds) == .leftAlone)
    #expect(due(usedAt: 120, now: 100 + MenuBarItemEnd.idleSeconds) == nil)
  }

  @Test func anAppThatDoesNotAnswerIsNotTakenForAClosedItem() {
    let menus = FakeMenus()
    let menu = menus.element([kAXRoleAttribute: kAXMenuRole as NSString]), popover = menus.element([kAXRoleAttribute: kAXPopoverRole as NSString])
    let item = menus.element([kAXSelectedAttribute: true as NSNumber, kAXChildrenAttribute: [menu] as NSArray])
    func parts() -> [AXUIElement]? { MenuBarItems.attachedParts(of: item, copy: menus.copy) }
    #expect(parts() == [menu])
    menus.set(menu, kAXRoleAttribute, .unreadable(.cannotComplete))
    #expect(parts() == nil)
    menus.set(menu, kAXRoleAttribute, kAXMenuRole as NSString)
    menus.set(item, kAXSelectedAttribute, .unreadable(.cannotComplete))
    #expect(parts() == nil)
    // A closed menu stays below its item, a closed popover does not.
    menus.set(item, kAXSelectedAttribute, false as NSNumber)
    #expect(parts() == [])
    menus.set(item, kAXChildrenAttribute, [popover] as NSArray)
    #expect(parts() == [popover])
  }

  @Test func anItemWhoseSubmenuCannotBeReadIsNotPressed() {
    let menus = FakeMenus()
    let app = menus.app()
    let item = menus.element([kAXRoleAttribute: kAXMenuItemRole as NSString, kAXTitleAttribute: "Export" as NSString])
    menus.set(item, kAXChildrenAttribute, .unreadable(.failure))
    #expect(check(item, menus, app) != nil)
  }

  // Logic Pro gives some of its items no parent.
  @Test func allowsAnItemWithoutAParent() {
    let menus = FakeMenus()
    let app = menus.app()
    let orphan = menus.element([kAXRoleAttribute: kAXMenuItemRole as NSString, kAXTitleAttribute: "Bounce…" as NSString])
    #expect(check(orphan, menus, app) == nil)
  }
}
