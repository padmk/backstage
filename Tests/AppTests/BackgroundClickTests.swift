@testable import App
import AppKit
import Testing

// A custom control that refuses the first mouse in an inactive window and records both halves of a click.
@MainActor private final class InactiveButton: NSView {
  var events: [NSEvent.EventType] = []
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
  override func mouseDown(with event: NSEvent) { events.append(event.type) }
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
