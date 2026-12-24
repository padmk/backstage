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
  // Statically linked frameworks have no bundle to inspect. Read bounded chunks of the app's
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

let coveredClick = HelperError(code: "point_covered", message: "This app takes a click only where its window shows, and something covers this point. Nothing was clicked.")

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
    try AccessGate.require(app, session: connection.session)
  }
  try requireSameProcess(app)
  try requireUserNotWorking(in: app)
  guard !isScreenLocked(), onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) != app.pid,
        windowNumber(of: window) == number, frame(of: window) == box else {
    throw HelperError(code: "action_failed", message: "The screen locked or the window changed. Nothing was clicked.")
  }
}

func withVisibleClick(app: AppIdentity, window: AXUIElement, number: CGWindowID, box: CGRect, point: CGPoint, perform: () throws -> Void) throws {
  try requireClickWindow(app: app, window: window, number: number, box: box)
  guard clickIsExposed(point, number: number) else { throw coveredClick }
  try withLocalActivation(window: number, app: app, perform: perform)
}
