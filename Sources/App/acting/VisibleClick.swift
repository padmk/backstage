// JUCE checks the actual window under the event point and requests activation on mouseDown.
// Only opt in for a frame-only window and the framework's paired Cocoa class prefixes.
import AppKit
import Synchronization

private let runtimeCache = Mutex<[pid_t: (ProcessStart, Bool)]>([:])

private let juceViewMarker = Data("JUCEView_".utf8)
private let juceWindowMarker = Data("JUCEWindow_".utf8)
private let maxRuntimeScanBytes = 128 * (1 << 20)
private let runtimeOverlapBytes = 4096

func hasCustomWindowClasses(_ bytes: Data) -> Bool {
  bytes.range(of: juceViewMarker) != nil && bytes.range(of: juceWindowMarker) != nil
}

func usesCustomWindowRuntime(_ app: AppIdentity) throws -> Bool {
  try requireSameProcess(app)
  guard let start = app.processStart else { return false }
  if let known = runtimeCache.withLock({ $0[app.pid] }), known.0 == start { return known.1 }
  guard let path = executablePath(of: app.pid) else { return false }
  try requireSameProcess(app)
  let found = hasCustomWindowClasses(inFileAt: path)
  try requireSameProcess(app)
  runtimeCache.withLock { cache in
    if cache.count >= 128 { cache.removeAll() }
    cache[app.pid] = (start, found)
  }
  return found
}

func hasCustomWindowClasses(inFileAt path: String, chunkSize: Int = 1 << 20) -> Bool {
  // Statically linked frameworks have no bundle to inspect. Read bounded chunks of the app's
  // executable only. Overlap covers class names crossing a chunk boundary, while both markers
  // are tracked independently so widely separated classes still match.
  let step = max(chunkSize, max(juceViewMarker.count, juceWindowMarker.count))
  let overlap = min(runtimeOverlapBytes, step)
  do {
    let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { file.closeFile() }
    var tail = Data()
    var scanned = 0
    var foundView = false
    var foundWindow = false
    while scanned < maxRuntimeScanBytes {
      let remaining = maxRuntimeScanBytes - scanned
      let done: Bool = try autoreleasepool {
        guard let chunk = try file.read(upToCount: min(step, remaining)), !chunk.isEmpty else { return true }
        scanned += chunk.count
        tail.append(chunk)
        if !foundView, tail.range(of: juceViewMarker) != nil { foundView = true }
        if !foundWindow, tail.range(of: juceWindowMarker) != nil { foundWindow = true }
        if foundView && foundWindow { return true }
        tail = tail.count > overlap ? Data(tail.suffix(overlap)) : tail
        return false
      }
      if foundView && foundWindow { return true }
      if done { break }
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
