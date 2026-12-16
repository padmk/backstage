@testable import App
import AppKit
import Testing

// A custom control that refuses the first mouse in an inactive window and records both halves of a click.
@MainActor private final class InactiveButton: NSView {
  var events: [NSEvent.EventType] = []
  var activeAtPress: [Bool] = []
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
  override func mouseDown(with event: NSEvent) {
    activeAtPress.append(NSApp.isActive)
    events.append(event.type)
  }
  override func mouseUp(with event: NSEvent) { events.append(event.type) }
}

// Run alone in a graphical session. All events stay inside this process, even on failure.
@Test(.enabled(if: ProcessInfo.processInfo.environment["INACTIVE_FIXTURE"] == "1"))
@MainActor func inactiveWindowClick() throws {
  let app = NSApplication.shared
  _ = app.setActivationPolicy(.prohibited)
  try #require(app.activationPolicy() == .prohibited)
  let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
  let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200),
                        styleMask: [.titled], backing: .buffered, defer: false)
  let button = InactiveButton(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
  button.setAccessibilityElement(false)
  window.contentView = button
  window.alphaValue = 0
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  app.finishLaunching()
  try #require(!app.isActive && !window.isKeyWindow)
  let top = try #require(NSScreen.screens.first).frame.maxY
  let target = PointerTarget(window: CGWindowID(window.windowNumber), origin: CGPoint(x: window.frame.minX, y: top - window.frame.maxY))
  let point = CGPoint(x: window.frame.midX, y: top - window.frame.midY)
  var style = ClickStyle()
  style.uncounted = useUncountedClick(style: style, count: 1, atCoordinates: true, inactive: !app.isActive) { true }
  let identity = AppIdentity(pid: getpid(), bundleId: "fixture", name: "Fixture", processStart: processStart(of: getpid()), path: nil)
  // Compare the real cursor across dispatch, outside window setup and the queue drain.
  let cursor = NSEvent.mouseLocation
  try postClick(at: point, target: target, app: identity, count: 1, style: style)
  #expect(cursor == NSEvent.mouseLocation)
  let deadline = Date().addingTimeInterval(0.3)
  while Date() < deadline, let event = app.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: deadline,
                                                      inMode: .default, dequeue: true) {
    try #require(event.window === window)
    #expect(event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty)
    #expect(event.clickCount == 0)
    app.sendEvent(event)
  }
  #expect(button.events == [.leftMouseDown, .leftMouseUp])
  #expect(!app.isActive && !window.isKeyWindow)
  #expect(front == NSWorkspace.shared.frontmostApplication?.processIdentifier)
  #expect(button.activeAtPress == [false])

  // Drain the local notifications in order, as an app with its own event loop would.
  func drain() {
    let end = Date().addingTimeInterval(0.25)
    while Date() < end, let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
      app.sendEvent(event)
      #expect(front == NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }
  }
  for _ in 0..<2 {
    try withLocalActivation(window: CGWindowID(window.windowNumber), app: identity) {
      drain()
      try #require(app.isActive)
      try postClick(at: point, target: target, app: identity, count: 1, style: style)
      drain()
    }
    drain()
    try #require(!app.isActive)
  }
  #expect(button.activeAtPress == [false, true, true])
  #expect(button.events == Array(repeating: [NSEvent.EventType.leftMouseDown, .leftMouseUp], count: 3).flatMap { $0 })
  struct Refused: Error {}
  do {
    try withLocalActivation(window: CGWindowID(window.windowNumber), app: identity) {
      drain()
      throw Refused()
    }
    Issue.record("The refusal was lost")
  } catch is Refused {}
  drain()
  #expect(!app.isActive && !window.isKeyWindow)
  #expect(button.events.count == 6)
}

@Test func onlyWindowFurnitureCountsAsFrame() {
  for button in ["AXCloseButton", "AXFullScreenButton", "AXMinimizeButton", "AXZoomButton"] {
    #expect(isFrameChild(subrole: button, role: "AXButton", title: "Test", value: nil))
  }
  #expect(isFrameChild(subrole: nil, role: "AXStaticText", title: "Test", value: "Test"))
  #expect(!isFrameChild(subrole: nil, role: "AXStaticText", title: "Test", value: "Install"))
  #expect(!isFrameChild(subrole: nil, role: "AXStaticText", title: nil, value: nil))
  #expect(!isFrameChild(subrole: nil, role: "AXButton", title: "Test", value: "Test"))
  #expect(!isFrameChild(subrole: nil, role: nil, title: nil, value: nil))
}

@Test func onlyPlainInactiveCoordinateClicksAreUncounted() throws {
  func selected(_ style: ClickStyle = ClickStyle(), count: Int = 1, coordinates: Bool = true,
                inactive: Bool = true, frameOnly: Bool = true) -> Bool {
    useUncountedClick(style: style, count: count, atCoordinates: coordinates, inactive: inactive) { frameOnly }
  }
  #expect(selected())
  #expect(!selected(inactive: false))
  #expect(!selected(frameOnly: false))
  #expect(!selected(coordinates: false))
  #expect(!selected(ClickStyle(button: .center)))
  #expect(!selected(ClickStyle(flags: .maskCommand)))
  for count in [2, 3] { #expect(!selected(count: count)) }
  for click in 1...3 {
    let event = try backgroundClickEvent(.leftMouseDown, at: .zero, source: nil, target: PointerTarget(window: 1, origin: .zero),
                                         pid: getpid(), style: ClickStyle(), click: click, gesture: 123)
    #expect(event.getIntegerValueField(.mouseEventClickState) == Int64(click))
  }
}

@Test func customWindowDetectionRequiresBothClassPrefixes() {
  #expect(!hasCustomWindowClasses(Data("Example audio app".utf8)))
  #expect(!hasCustomWindowClasses(Data("JUCEView_".utf8)))
  #expect(!hasCustomWindowClasses(Data("JUCEWindow_".utf8)))
  #expect(hasCustomWindowClasses(Data("JUCEView_123\0JUCEWindow_123".utf8)))
}

@Test func temporaryPositionsFitAndLeaveThePointerAlone() throws {
  let original = CGRect(x: 1208, y: 341, width: 1024, height: 760)
  let areas = [CGRect(x: 0, y: 30, width: 3440, height: 1410), CGRect(x: -2560, y: 0, width: 2560, height: 1440)]
  let cursor = CGPoint(x: 230, y: 450)
  let options = clickPlacements(original: original, areas: areas, cursor: cursor)
  #expect(!options.contains(original))
  #expect(options.contains { $0.minX < 0 })
  #expect(options.allSatisfy { box in
    box.size == original.size && !box.contains(cursor) && areas.contains(where: { $0.contains(box) })
  })
  let distances = options.map { hypot($0.minX - original.minX, $0.minY - original.minY) }
  #expect(distances == distances.sorted())
  #expect(clickPlacements(original: original, areas: [original, CGRect(x: 0, y: 0, width: 800, height: 600)], cursor: cursor).isEmpty)
}

@Test func aStoppedClickRestoresOnlyItsOwnMove() {
  let original = CGRect(x: 100, y: 200, width: 400, height: 300)
  let temporary = original.offsetBy(dx: 100, dy: 0)
  let userMove = original.offsetBy(dx: 40, dy: 100)
  for observed in [temporary, original, userMove, nil] {
    var position = observed
    var clicks = 0
    var restores = 0
    do {
      try withTemporaryPosition(original: original, temporary: temporary, current: { position }, restore: {
        restores += 1
        position = original
        return true
      }) {
        clicks += 1
        throw HelperError(code: "cancelled", message: "Stopped")
      }
      Issue.record("Lost cancellation")
    } catch let error as HelperError {
      #expect(error.code == (observed == temporary || observed == original ? "cancelled" : "outcome_unknown"))
    } catch { Issue.record(error) }
    #expect(clicks == 1)
    #expect(restores == (observed == temporary ? 1 : 0))
    #expect(position == (observed == temporary ? original : observed))
  }
}

@Test func unconfirmedRestorationNeverRepeatsTheClick() {
  let original = CGRect(x: 50, y: 50, width: 300, height: 200)
  let temporary = original.offsetBy(dx: 300, dy: 0)
  var clicks = 0
  do {
    try withTemporaryPosition(original: original, temporary: temporary, current: { temporary }, restore: { true }) {
      clicks += 1
    }
    Issue.record("Reported success despite missing restoration")
  } catch let error as HelperError {
    #expect(error.code == "outcome_unknown")
  } catch { Issue.record(error) }
  #expect(clicks == 1)
}

@Test func losingTheProcessDuringCleanupNeverSuggestsAnotherClick() {
  let original = CGRect(x: 50, y: 50, width: 300, height: 200)
  let temporary = original.offsetBy(dx: 300, dy: 0)
  for lostAfterRestore in [false, true] {
    var restored = false
    do {
      try withTemporaryPosition(original: original, temporary: temporary, current: {
        if lostAfterRestore && !restored { return temporary }
        throw HelperError(code: "app_changed", message: "Try again.")
      }, restore: {
        restored = true
        return true
      }) {
        throw HelperError(code: "outcome_unknown", message: "Click sent.")
      }
      Issue.record("Lost the click outcome")
    } catch let error as HelperError {
      #expect(error.code == "outcome_unknown")
    } catch { Issue.record(error) }
    #expect(restored == lostAfterRestore)
  }
}
