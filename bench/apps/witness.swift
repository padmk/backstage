// Watches the screen while the suite runs and prints, as JSON lines, everything an agent's work must never do: a window of
// any layer that comes over the user's windows, a window raised over another, a change of the front app, a moved pointer.
// It asks the window server itself, so it does not share Backstage's idea of which windows count. "user" is real input.

import AppKit
import IOKit

func say(_ event: String, _ detail: [String: Any]) {
  let line: [String: Any] = detail.merging(["event": event, "at": Date().timeIntervalSince1970]) { first, _ in first }
  // Strings and numbers always serialize.
  guard let data = try? JSONSerialization.data(withJSONObject: line) else { return }
  FileHandle.standardOutput.write(data + Data([0x0a]))
}

struct Seen: Equatable { let number: Int, pid: Int, owner: String, layer: Int, bounds: CGRect }

func windows(_ options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]) -> [Seen] {
  (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { info in
    guard (info[kCGWindowAlpha as String] as? Double ?? 1) > 0, let number = info[kCGWindowNumber as String] as? Int,
          let box = info[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: box)
    else { return nil }
    // Told apart by `isHopping`.
    if info[kCGWindowOwnerName as String] as? String == "Dock", bounds.size == CGDisplayBounds(CGMainDisplayID()).size { return nil }
    return Seen(number: number, pid: info[kCGWindowOwnerPID as String] as? Int ?? 0, owner: info[kCGWindowOwnerName as String] as? String ?? "?", layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds)
  }
}

let step = 24.0
let points = NSScreen.screens.flatMap { screen -> [CGPoint] in
  let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
  let area = CGDisplayBounds(id)
  return stride(from: area.minX + 12, to: area.maxX, by: step).flatMap { x in stride(from: area.minY + 12, to: area.maxY, by: step).map { CGPoint(x: x, y: $0) } }
}

// `witness order` tells once which app is in front and how the ordinary windows lie, front to back.
if CommandLine.arguments.dropFirst() == ["order"] {
  say("order", ["front": NSWorkspace.shared.frontmostApplication?.localizedName ?? "none", "windows": windows().filter { $0.layer == 0 }.map { "\($0.owner) \($0.number)" }])
  exit(0)
}

// `witness windows <pid>` tells once which windows the process has, whether each shows, how many of its points nothing covers, and
// whether no other app has a window on its display, as on the Space of a window in full screen.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "windows" {
  let list = windows(), own = CommandLine.arguments[2]
  let displays = NSScreen.screens.map { CGDisplayBounds($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0) }
  // The pointer is a window of its own at the very top.
  let solid = list.filter { $0.layer < 2_000_000_000 }
  let all = windows([.optionAll, .excludeDesktopElements]).filter { $0.layer == 0 && "\($0.pid)" == own }.map { window -> [String: Any] in
    let free = points.filter { point in solid.first { $0.bounds.contains(point) }?.number == window.number }.count
    let shows = solid.contains { $0.number == window.number }
    let display = displays.first { $0.contains(CGPoint(x: window.bounds.midX, y: window.bounds.midY)) }
    let isAlone = shows && !solid.contains { other in other.layer == 0 && "\(other.pid)" != own && display?.intersects(other.bounds) == true }
    return ["number": window.number, "shows": shows, "width": window.bounds.width, "height": window.bounds.height, "free": free, "alone": isAlone]
  }
  say("windows", ["all": all, "hidden": Int32(own).flatMap(NSRunningApplication.init(processIdentifier:))?.isHidden == true])
  exit(0)
}

// `witness launch <app> <arguments>` starts a copy of an app that Backstage cannot start with arguments. Chrome shows itself also when it
// is started hidden, so it is hidden again until it has been quiet for a while.
if CommandLine.arguments.count > 3, CommandLine.arguments[1] == "launch" {
  let configuration = NSWorkspace.OpenConfiguration()
  (configuration.activates, configuration.hides, configuration.createsNewApplicationInstance) = (false, true, true)
  configuration.arguments = Array(CommandLine.arguments[3...])
  NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: CommandLine.arguments[2]), configuration: configuration) { app, problem in
    // What is known of an app is brought up to date on the main thread only, between two turns of its run loop.
    DispatchQueue.main.async {
      guard let app else { print(problem.map { "\($0)" } ?? "not started"); exit(1) }
      let deadline = Date().addingTimeInterval(10)
      var quietSince = Date()
      Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { _ in
        if app.isTerminated || Date() > deadline { print("did not start hidden"); exit(1) }
        if !app.isHidden { app.hide(); quietSince = Date() }
        if Date().timeIntervalSince(quietSince) >= 1.5 { exit(0) }
      }
    }
  }
  RunLoop.main.run()
}

// The number of the window on top at each point, 0 for the desktop.
func top(_ list: [Seen]) -> [Int] { points.map { point in list.first { $0.bounds.contains(point) }?.number ?? 0 } }

// Seconds since the last event of a real device. CGEventSource also counts keys posted to an app.
let devices = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
func idle() -> Double {
  let time = IORegistryEntryCreateCFProperty(devices, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Double
  return (time ?? 0) / 1e9
}

var order: [Seen] = [], shown: [Int] = [], sawInput = idle(), front = NSWorkspace.shared.frontmostApplication?.processIdentifier, pointer = CGEvent(source: nil)?.location ?? .zero
// One that is there from the start is not of the trial.
var hopsSince: Double?, toldHops = isHopping()
var samples = 0, changed = Date().timeIntervalSince1970, reported = 0.0

// The Dock lays a transparent window over the whole screen while an icon hops.
func isHopping() -> Bool {
  let size = CGDisplayBounds(CGMainDisplayID()).size
  return (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).contains { info in
    info[kCGWindowOwnerName as String] as? String == "Dock" && (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }?.size == size
  }
}

func look() {
  samples += 1
  let quiet = idle()
  if quiet < sawInput { say("user", [:]) }
  sawInput = quiet
  let app = NSWorkspace.shared.frontmostApplication
  if app?.processIdentifier != front {
    changed = Date().timeIntervalSince1970
    front = app?.processIdentifier
    say("front", ["app": app?.localizedName ?? "?"])
  }
  let place = CGEvent(source: nil)?.location ?? .zero
  if place != pointer { pointer = place; say("pointer", [:]) }
  // The Dock starts a hop at once, and one that is taken back ends within about a second.
  let now = Date().timeIntervalSince1970
  if !isHopping() { (hopsSince, toldHops) = (nil, false) } else if hopsSince == nil { hopsSince = now }
  if let since = hopsSince, now - since > 1.5, !toldHops { toldHops = true; say("hops", ["owner": "Dock", "since": since]) }
  // The pointer is a window of its own at the very top.
  // A window that only moves can cover another one as well as one that comes up.
  let list = windows().filter { $0.layer < 2_000_000_000 }
  guard list != order else { return }
  changed = Date().timeIntervalSince1970
  let picture = top(list)
  if !shown.isEmpty {
    let known = Dictionary(list.map { ($0.number, $0) }) { first, _ in first }
    var covering: [Int: Int] = [:]
    // Only where the earlier window still is: one that moved away uncovers what was behind it.
    for (point, (before, after)) in zip(points, zip(shown, picture)) where before != after && after != 0 && known[before]?.bounds.contains(point) == true { covering[after, default: 0] += 1 }
    for (number, count) in covering { if let window = known[number] {
      say("covers", ["window": number, "owner": window.owner, "layer": window.layer, "points": count, "size": "\(Int(window.bounds.width))x\(Int(window.bounds.height))", "is_new": !order.contains { $0.number == number }])
    } }
  }
  order = list
  shown = picture
}

look()
say("watching", ["points": points.count, "windows": order.count])
// A checkpoint follows a completed sample on the same stream as incidents. The runner can then
// close a trial knowing the reader caught up, even if the Mac was busy.
let timer = Timer(timeInterval: 0.004, repeats: true) { _ in
  MainActor.assumeIsolated {
    let at = Date().timeIntervalSince1970
    look()
    if at - reported >= 0.02 {
      say("samples", ["count": samples, "changed": changed, "at": at])
      reported = at
      samples = 0
    }
  }
}
RunLoop.main.add(timer, forMode: .common)
RunLoop.main.run()
