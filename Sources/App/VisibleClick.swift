// JUCE checks the actual window under the event point and requests activation on mouseDown.
// Only opt in for a frame-only window and the framework's paired Cocoa class prefixes.
import AppKit
import Synchronization

private let runtimeCache = Mutex<[pid_t: (ProcessStart, Bool)]>([:])

func hasCustomWindowClasses(_ bytes: Data) -> Bool {
  bytes.range(of: Data("JUCEView_".utf8)) != nil && bytes.range(of: Data("JUCEWindow_".utf8)) != nil
}

func usesCustomWindowRuntime(_ app: AppIdentity) throws -> Bool {
  try requireSameProcess(app)
  guard let start = app.processStart else { return false }
  if let known = runtimeCache.withLock({ $0[app.pid] }), known.0 == start { return known.1 }
  guard let path = executablePath(of: app.pid) else { return false }
  try requireSameProcess(app)
  let found = inspectWindowRuntime(path)
  try requireSameProcess(app)
  runtimeCache.withLock { cache in
    if cache.count >= 128 { cache.removeAll() }
    cache[app.pid] = (start, found)
  }
  return found
}

private func inspectWindowRuntime(_ path: String) -> Bool {
  // Statically linked frameworks have no bundle to inspect. Read bounded chunks of the approved
  // executable only. Overlap covers class names crossing a chunk boundary.
  do {
    let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { file.closeFile() }
    var tail = Data()
    for _ in 0..<128 {
      guard let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
      tail.append(chunk)
      if hasCustomWindowClasses(tail) { return true }
      tail = Data(tail.suffix(4096))
    }
  } catch {
    // An unreadable executable gives no evidence that this window needs special handling.
    return false
  }
  return false
}

let coveredClick = HelperError(code: "point_covered", message: "This app requires an exposed point. Nothing was clicked.")

// Use the same AppKit hit test as the view. A transparent overlay in the window list may pass input through.
func clickIsExposed(_ point: CGPoint, number: CGWindowID) -> Bool {
  onMain {
    guard let top = NSScreen.screens.first?.frame.maxY else { return false }
    return NSWindow.windowNumber(at: CGPoint(x: point.x, y: top - point.y), belowWindowWithWindowNumber: 0) == Int(number)
  }
}

func requireClickWindow(app: AppIdentity, window: AXUIElement, number: CGWindowID, box: CGRect) throws {
  if let connection = currentConnection() {
    try connection.throwIfStopped()
    try ApprovalGate.require(app, session: connection.session)
  }
  try requireSameProcess(app)
  try requireUserNotWorking(in: app)
  guard !isScreenLocked(), onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) != app.pid,
        windowNumber(of: window) == number, frame(of: window) == box else {
    throw HelperError(code: "action_failed", message: "The screen locked or the window changed. Nothing was clicked.")
  }
}

// Prefer a short move on the current display. The complete window must fit, away from the
// user's pointer. The hit test after placement is authoritative.
func clickPlacements(original: CGRect, areas: [CGRect], cursor: CGPoint) -> [CGRect] {
  var options = Set<CGPoint>()
  for area in areas where area.width >= original.width && area.height >= original.height {
    let maxX = area.maxX - original.width, maxY = area.maxY - original.height
    func samples(_ low: CGFloat, _ high: CGFloat, _ current: CGFloat) -> [CGFloat] {
      [min(max(current, low), high)] + (0...4).map { low + (high - low) * CGFloat($0) / 4 }
    }
    let xs = samples(area.minX, maxX, original.minX)
    let ys = samples(area.minY, maxY, original.minY)
    for x in xs {
      for y in ys { options.insert(CGPoint(x: x.rounded(), y: y.rounded())) }
    }
  }
  return options.map { CGRect(origin: $0, size: original.size) }.filter {
    $0 != original && !$0.insetBy(dx: -16, dy: -16).contains(cursor)
  }.sorted { hypot($0.minX - original.minX, $0.minY - original.minY) < hypot($1.minX - original.minX, $1.minY - original.minY) }
}

private func placement(for original: CGRect, point: CGPoint, number: CGWindowID) -> CGRect? {
  guard let cursor = CGEvent(source: nil)?.location,
        let above = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, number) as? [JSON] else { return nil }
  let covering = Set(above.compactMap { $0[kCGWindowNumber as String] as? Int })
  let choices = clickPlacements(original: original, areas: displays().map(\.visible), cursor: cursor)
  return onMain {
    guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
    return choices.first { box in
      let p = CGPoint(x: point.x + box.minX - original.minX, y: top - (point.y + box.minY - original.minY))
      return !covering.contains(NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0))
    }
  }
}

func withVisibleClick(app: AppIdentity, window: AXUIElement, number: CGWindowID, original: CGRect, point: CGPoint,
                      perform: (CGRect, CGPoint) throws -> Void) throws {
  try requireClickWindow(app: app, window: window, number: number, box: original)
  func click(_ box: CGRect) throws {
    let location = CGPoint(x: point.x + box.minX - original.minX, y: point.y + box.minY - original.minY)
    guard clickIsExposed(location, number: number) else { throw coveredClick }
    try withLocalActivation(window: number, app: app) {
      try perform(box, location)
    }
  }
  if clickIsExposed(point, number: number) { return try click(original) }
  guard let running = try runningApplication(app), !onMain({ running.isHidden }),
        let shown = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [JSON],
        shown.contains(where: { $0[kCGWindowNumber as String] as? CGWindowID == number && $0[kCGWindowOwnerPID as String] as? pid_t == app.pid }),
        isSettable(window, kAXPositionAttribute), !boolAttribute(window, kAXMinimizedAttribute),
        !boolAttribute(window, "AXFullScreen"), let box = placement(for: original, point: point, number: number) else { throw coveredClick }
  try requireClickWindow(app: app, window: window, number: number, box: original)
  guard let cursor = CGEvent(source: nil)?.location, !box.contains(cursor) else { throw coveredClick }
  let moved = try setAXAttribute(window, kAXPositionAttribute, axValue(box.origin))
  try withTemporaryPosition(original: original, temporary: box, current: {
    try requireSameProcess(app)
    return windowNumber(of: window) == number ? frame(of: window) : nil
  }, restore: {
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue(original.origin)) == .success
  }) {
    guard moved == .success else { throw axFailure(moved, "positioning the window") }
    sleep(seconds: 0.06)
    try requireClickWindow(app: app, window: window, number: number, box: box)
    try click(box)
  }
}

// Cleanup belongs to the original effect and must run after cancellation too. Never override
// a move or resize that happened while we waited.
func withTemporaryPosition(original: CGRect, temporary: CGRect, current: () throws -> CGRect?, restore: () -> Bool,
                           perform: () throws -> Void) throws {
  let result = Result { try perform() }
  // Once the click may have been posted, losing the process makes its outcome
  // unknown. A pre-dispatch error suggesting a retry would risk a second click.
  func observedFrame() -> CGRect? {
    // An identity check failure means the original frame is no longer available.
    try? current()
  }
  guard let after = observedFrame(), after == temporary || after == original else {
    throw HelperError(code: "outcome_unknown", message: "The window changed during the click. Its position was left alone. Check the result before continuing.")
  }
  if after == temporary {
    guard restore(), observedFrame() == original else {
      throw HelperError(code: "outcome_unknown", message: "Could not confirm the window returned to its original position. Check the window and click result.")
    }
  }
  try result.get()
}
