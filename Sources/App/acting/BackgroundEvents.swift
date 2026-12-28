// The private window server calls that deliver pointer input to an app without bringing it to the front. Each is
// looked up at run time, so a macOS release without one falls back to the public API instead of crashing.

import AppKit
import ApplicationServices
import Synchronization

// Unsafe only to the compiler: dlopen's handle is never changed or closed, and dlsym may use it from any thread.
nonisolated(unsafe) let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)

func lookUp<Function>(_ name: String, as type: Function.Type, in library: UnsafeMutableRawPointer?) -> Function? {
  dlsym(library, name).map { unsafeBitCast($0, to: type) }
}

private typealias PostToPid = @convention(c) (pid_t, CGEvent) -> Void
typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
private typealias WindowOfElement = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

// This process's connection to the window server, which its calls about windows and Spaces ask for.
let mainConnection: (@convention(c) () -> Int32)? = lookUp("SLSMainConnectionID", as: (@convention(c) () -> Int32).self, in: skyLight)

// Unlike the public call, it also tells the system the input is live.
private let postToPid = lookUp("SLEventPostToPid", as: PostToPid.self, in: skyLight)
let setEventWindowLocation: SetWindowLocation? = lookUp("CGEventSetWindowLocation", as: SetWindowLocation.self, in: skyLight)
private let windowOfElement = lookUp("_AXUIElementGetWindow", as: WindowOfElement.self, in: dlopen(nil, RTLD_NOW))

// Which private calls this macOS still has; each missing one falls back to a public call or a clear error.
func privateCallAvailability() -> JSON {
  ["post_to_pid": postToPid != nil, "set_window_location": setEventWindowLocation != nil, "window_of_element": windowOfElement != nil,
   "post_event_record": postEventRecord != nil, "windows_on_other_spaces": OtherSpaces.areReachable, "capture_locked_window": lockedCaptureAvailable,
   "attached_windows": attachedWindowsAreKnown, "attention": Attention.isReachable, "file_panels": filePanelsAreReachable, "cover": coverIsAvailable]
}

let pointerEventGap = 0.03
// The event subtype background windows accept for clicks: with it, a click reaches a window that is not key.
let touchSubtype: Int64 = 3

func post(_ event: CGEvent, to pid: pid_t, _ start: EffectStart) {
  if let postToPid {
    postToPid(pid, event)
  } else {
    postToProcess(event, pid: pid, start)
  }
}

func windowNumber(of window: AXUIElement) -> CGWindowID? {
  var number = CGWindowID(0)
  guard let windowOfElement, windowOfElement(window, &number) == .success, number != 0 else { return nil }
  return number
}

// The target for a point inside `element`, or inside the window it belongs to.
func pointerTarget(for element: AXUIElement) -> PointerTarget {
  let window = stringAttribute(element, kAXRoleAttribute) == kAXWindowRole
    ? element
    : elementAttribute(element, kAXWindowAttribute)
  guard let window, let box = frame(of: window) else { return PointerTarget(window: nil, origin: .zero) }
  return PointerTarget(window: windowNumber(of: window), origin: box.origin)
}

private typealias PostEventRecord = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Int32
private typealias ProcessForPid = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32

private let postEventRecord = lookUp("SLPSPostEventRecordTo", as: PostEventRecord.self, in: skyLight)
private let processForPid = lookUp("GetProcessForPID", as: ProcessForPid.self, in: dlopen(nil, RTLD_NOW))
// The app drops a record that arrives while it still handles the one before.
private let keyRecordSettleSeconds = 0.12

private func windowRecord(kind: UInt8, window: CGWindowID) -> [UInt8] {
  var record = [UInt8](repeating: 0, count: 0xF8)
  record[0x04] = 0xF8
  record[0x08] = kind
  withUnsafeBytes(of: window.littleEndian) { bytes in
    for index in 0..<4 { record[0x3C + index] = bytes[index] }
  }
  return record
}

// Some custom views explicitly activate their process on mouseDown if NSApp.isActive is false.
// Pair the app-local AppKit notifications without making a window key or sending a second click.
// The matching notification must go out even if the request times out or the menu check fails.
func withLocalActivation(window: CGWindowID, app: AppIdentity, makingKey: Bool = false, perform: () throws -> Void) throws {
  let unavailable = HelperError(code: "action_failed", message: "Cannot prepare this window for background input. Nothing was clicked.")
  guard let postEventRecord, let processForPid else { throw unavailable }
  try requireSameProcess(app)
  var serial = [UInt8](repeating: 0, count: 8)
  guard processForPid(app.pid, &serial) == 0 else { throw unavailable }
  let input = ProcessInput(app)
  let start = try beginEffect()
  func notify(_ state: UInt8) throws -> Bool {
    var record = windowRecord(kind: 0x0D, window: window)
    record[0x8A] = state
    return try input.postRecord(start) { postEventRecord(serial, record) == 0 }
  }
  guard try notify(1) else { throw unavailable }
  let result = Result {
    sleep(seconds: keyRecordSettleSeconds)
    try requireSameProcess(app)
    if makingKey {
      try postKeyRecords(window: window, serial: serial, input: input, start)
      sleep(seconds: keyRecordSettleSeconds)
    }
    try perform()
  }
  // If the user switched to this app, its actual activation takes precedence.
  if onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) != app.pid {
    guard try notify(2) else {
      throw HelperError(code: "outcome_unknown", message: "Could not restore the window’s inactive state. Check the result before continuing.")
    }
  }
  try result.get()
}

// Chromium takes pointer and key input only in its key window, and a window in an app the user is not using
// is not key. These records make `window` key inside the app, without activating the app or raising the
// window, so the user's front app keeps its focus. Returns whether every record was posted.
// The serial number is taken while the pid still runs the app's process, and each record checks that again. Records
// that went out reached only that process, so input that then stops with app_changed changed nothing that stays.
// An app that takes itself for active keeps the key window it has, so for another one (`insteadOfAnother`) it hears first
// that it is not (AppKit, macOS 27.3.1).
func makeKeyInApp(window: CGWindowID, app: AppIdentity, insteadOfAnother: Bool = false, _ start: EffectStart) throws -> Bool {
  guard let postEventRecord, let processForPid else { return false }
  try requireSameProcess(app)
  var serial = [UInt8](repeating: 0, count: 8)
  guard processForPid(app.pid, &serial) == 0 else { return false }
  let input = ProcessInput(app)
  var focus = windowRecord(kind: 0x0D, window: window)
  // Only then: the page hears of it as of its window losing the focus.
  let isHiddenSince = HiddenSinceKey.forget(app.pid)
  if isHiddenSince || insteadOfAnother, boolAttribute(AXUIElementCreateApplication(app.pid), kAXFrontmostAttribute) {
    focus[0x8A] = 0x02
    _ = try input.postRecord(start) { postEventRecord(serial, focus) == 0 }
    sleep(seconds: keyRecordSettleSeconds)
  }
  focus[0x8A] = 0x01
  var posted = try input.postRecord(start) { postEventRecord(serial, focus) == 0 }
  sleep(seconds: keyRecordSettleSeconds)
  posted = try postKeyRecords(window: window, serial: serial, input: input, start) && posted
  sleep(seconds: keyRecordSettleSeconds)
  return posted
}

@discardableResult
private func postKeyRecords(window: CGWindowID, serial: [UInt8], input: ProcessInput, _ start: EffectStart) throws -> Bool {
  guard let postEventRecord else { return false }
  var posted = true
  for kind: UInt8 in [0x01, 0x02] {
    var makeKey = windowRecord(kind: kind, window: window)
    makeKey[0x3A] = 0x10
    for index in 0x20..<0x30 { makeKey[index] = 0xFF }
    posted = try input.postRecord(start) { postEventRecord(serial, makeKey) == 0 } && posted
  }
  return posted
}
