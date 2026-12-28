// A still picture over the place where an app's window is about to flash up, while the user's own windows are put back over
// it. It covers only that place, so everything else on the screen goes on moving. The window in front is left out of
// it, since it stays on top anyway and the user may be typing there.
//
// Clicks go through the picture to the window under it, which the user cannot see (measured on macOS 27.3.1). So there is no
// picture where the pointer is, and it goes away as the pointer comes to it.

import AppKit

private typealias PictureOfWindows = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
// 15 to 35 ms for a whole display, where ScreenCaptureKit takes about 170 ms.
private let pictureOfWindows = lookUp("CGWindowListCreateImageFromArray", as: PictureOfWindows.self,
                                      in: dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW))
var coverIsAvailable: Bool { pictureOfWindows != nil }

// The shadow of a window lies around it.
private let shadowMargin: CGFloat = 60
// Whatever happens meanwhile, the user's screen does not stand still for longer.
private let longestCoverSeconds = 0.6
private let coverShowSeconds = 0.15
// Two frames, until what the window server lists is on the display, or what lies under the picture is in order.
private let framesSeconds = 0.035
private let coverWatchSeconds = 0.008

// The parts of the displays to cover for windows at these places. Empty where the front app hides them anyway, and nil where
// the pointer is over one, outside the windows in front.
func partsToCover(_ places: [CGRect], on displays: [CGRect], front: [CGRect], pointer: CGPoint) -> [CGRect]? {
  var parts: [CGRect] = []
  for place in places {
    for display in displays {
      let part = place.insetBy(dx: -shadowMargin, dy: -shadowMargin).intersection(display).integral
      guard !place.intersection(display).isEmpty, !front.contains(where: { $0.contains(place.intersection(display)) }),
            !parts.contains(where: { $0.contains(part) }) else { continue }
      parts.append(part)
    }
  }
  return parts.contains { isOver(pointer, $0, front: front) } ? nil : parts
}

private func isOver(_ pointer: CGPoint, _ part: CGRect, front: [CGRect]) -> Bool {
  part.contains(pointer) && !front.contains { $0.contains(pointer) }
}

@MainActor final class Cover {
  private var panels: [NSPanel] = []
  private var watch: Timer?

  // Runs `body` with the places covered, or just runs it where they cannot be: without Screen Recording, on a locked screen,
  // or with the pointer there.
  nonisolated static func whileOver(_ places: [CGRect], front: pid_t?, _ body: () -> Void) {
    let cover = put(over: places, front: front)
    body()
    guard let cover else { return }
    sleep(seconds: framesSeconds)
    onMain { cover.lift() }
  }

  nonisolated private static func put(over places: [CGRect], front: pid_t?) -> Cover? {
    guard !places.isEmpty, !isScreenLocked(), CGPreflightScreenCaptureAccess(), let pictureOfWindows, let pointer = CGEvent(source: nil)?.location else { return nil }
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    let boxes = WindowOrder.now().staysOnTop(of: front)
    guard let parts = partsToCover(places, on: displays().map(\.frame), front: boxes, pointer: pointer), !parts.isEmpty else { return nil }
    // The desktop and the ordinary windows. What floats above them stays above the picture as well.
    var numbers: [UnsafeRawPointer?] = list.compactMap { info in
      guard let layer = info[kCGWindowLayer as String] as? Int, layer <= 0, let number = info[kCGWindowNumber as String] as? CGWindowID else { return nil }
      return UnsafeRawPointer(bitPattern: UInt(number))
    }
    // The call takes the bare numbers in an array, not objects.
    guard let windows = CFArrayCreate(nil, &numbers, numbers.count, nil) else { return nil }
    let pictures = parts.compactMap { part in pictureOfWindows(part, windows, 0).map { (part, $0.takeRetainedValue()) } }
    guard pictures.count == parts.count else { return nil }
    // The pointer may have come there while the pictures were taken.
    let made = onMain { () -> Cover? in
      guard let pointer = CGEvent(source: nil)?.location, !parts.contains(where: { isOver(pointer, $0, front: boxes) }) else { return nil }
      return Cover(pictures, holes: boxes, front: front)
    }
    guard let cover = made else { return nil }
    let shown = onMain { cover.panels.map { CGWindowID($0.windowNumber) } }, end = Date().addingTimeInterval(coverShowSeconds)
    while Date() < end, !Set(serverWindows(layers: 1..<2).filter(\.onScreen).map(\.id)).isSuperset(of: shown) { sleep(seconds: 0.002) }
    sleep(seconds: framesSeconds)
    return cover
  }

  private init(_ pictures: [(part: CGRect, image: CGImage)], holes: [CGRect], front: pid_t?) {
    let top = NSScreen.screens.first?.frame.height ?? 0
    for (part, image) in pictures {
      let frame = NSRect(x: part.minX, y: top - part.maxY, width: part.width, height: part.height)
      let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.level = NSWindow.Level(rawValue: 1)
      (panel.isOpaque, panel.backgroundColor, panel.hasShadow) = (false, .clear, false)
      (panel.ignoresMouseEvents, panel.hidesOnDeactivate, panel.canHide, panel.isReleasedWhenClosed) = (true, false, false, false)
      panel.animationBehavior = .none
      panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
      let layer = CALayer(), mask = CAShapeLayer()
      layer.frame = CGRect(origin: .zero, size: part.size)
      let free = holes.map { CGRect(x: $0.minX - part.minX, y: part.maxY - $0.maxY, width: $0.width, height: $0.height) }
        .reduce(CGPath(rect: layer.frame, transform: nil)) { $0.subtracting(CGPath(rect: $1, transform: nil)) }
      (mask.frame, mask.path) = (layer.frame, free)
      (layer.contents, layer.mask) = (image, mask)
      panel.contentView?.wantsLayer = true
      panel.contentView?.layer?.addSublayer(layer)
      panel.orderFrontRegardless()
      panels.append(panel)
    }
    let parts = pictures.map(\.part), end = ProcessInfo.processInfo.systemUptime + longestCoverSeconds
    let watch = Timer(timeInterval: coverWatchSeconds, repeats: true) { [weak self] _ in
      // Timers of the main run loop fire on the main thread.
      MainActor.assumeIsolated {
        let pointer = CGEvent(source: nil)?.location ?? .zero
        if ProcessInfo.processInfo.systemUptime > end || parts.contains(where: { isOver(pointer, $0, front: holes) })
          || NSWorkspace.shared.frontmostApplication?.processIdentifier != front { self?.lift() }
      }
    }
    RunLoop.main.add(watch, forMode: .common)
    self.watch = watch
  }

  private func lift() {
    watch?.invalidate()
    for panel in panels { panel.orderOut(nil) }
    panels = []
  }
}
