// Pages of Chromium and WebKit: having an app build the tree of its page, and finding the page in a window.

import AppKit
import ApplicationServices
import HelperLink
import Synchronization

// Chromium builds the tree of its pages only when asked, and some 2 s later (2.05 s on Electron 44, 2.1 s on Chrome for
// Testing), so whoever looks first waits for the page rather than taking an empty window for all there is.
private let askedProcesses = Mutex<[pid_t: ProcessStart?]>([:])
private let pageSeconds = 2.6
// A window that others cover whole builds none however long it is waited for. It shows its edge once Chromium listens.
private let coveredPageSeconds = 2.1
// On a busy Mac it took over 0.6 s.
private let webKitSeconds = 1.5

func prepareAccessibility(of application: AXUIElement, app: AppIdentity) {
  let pid = app.pid
  ScreenReaderMode.noteUse(of: pid)
  // A pid passes to other apps, which were not asked yet.
  let wasAsked = askedProcesses.withLock { asked in
    defer { asked[pid] = app.processStart }
    return asked[pid] == .some(app.processStart)
  }
  guard !wasAsked else { return }
  // Not through the effect gate: it only lets the app be read, and reads precede every effect.
  let answer = AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
  // An app that is still starting cannot be asked yet, and one that was not asked never shows its pages.
  if answer == .cannotComplete || answer == .invalidUIElement { return forgetAsking(pid) }
  // WebKit starts on its tree when first asked, and has it 0.1 s later.
  if answer != .success, interfaces(path: app.path).contains(.webKit) { return waitForWebKit(in: application) }
  // Browsers do not know that one, which is Electron's own.
  guard answer == .success || (isChromiumApp(path: app.path) && ScreenReaderMode.turnOn(for: application, pid: pid)) else { return }
  let deadline = Date().addingTimeInterval(windows(of: application).first.map(isCoveredNow) == true ? coveredPageSeconds : pageSeconds)
  while Date() < deadline, currentConnection()?.stopCause == nil {
    if let window = windows(of: application).first, hasPage(window, until: deadline) { return }
    sleep(seconds: 0.05)
  }
}

private func waitForWebKit(in application: AXUIElement) {
  let deadline = Date().addingTimeInterval(webKitSeconds)
  while let window = windows(of: application).first, holdsEmptyGroup(window, until: deadline), !hasPage(window, until: deadline), Date() < deadline, currentConnection()?.stopCause == nil { sleep(seconds: 0.03) }
}

// The view of a page that has not answered yet.
private func holdsEmptyGroup(_ window: AXUIElement, until deadline: Date) -> Bool {
  let connection = currentConnection()
  return (attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).contains { part in
    Date() < deadline && connection?.stopCause == nil && stringAttribute(part, kAXRoleAttribute) == kAXGroupRole && (attribute(part, kAXChildrenAttribute) as? [AXUIElement] ?? []).isEmpty
  }
}

private func forgetAsking(_ pid: pid_t) { askedProcesses.withLock { _ = $0.removeValue(forKey: pid) } }

// Browsers describe what they draw while a screen reader is there, which they tell by an attribute it sets.
// It makes them slower, so it is taken back once no agent has used the app for a while.
enum ScreenReaderMode {
  private static let attribute = "AXEnhancedUserInterface"
  private static let idleSeconds: TimeInterval = 600
  private static let checkSeconds: TimeInterval = 60
  // Meanwhile no other app can be asked for its page.
  private static let offSeconds: Float = 0.15
  private struct Use {
    var at = Date()
    // The process it was turned on in, since a pid can pass to another one.
    let start: ProcessStart?
  }

  // When each app it was turned on for was last used.
  private static let used = Mutex<[pid_t: Use]>([:])

  static func noteUse(of pid: pid_t) { used.withLock { $0[pid]?.at = Date() } }

  // Whether it is on now. One that was on already, for a screen reader, stays that one's.
  static func turnOn(for application: AXUIElement, pid: pid_t) -> Bool {
    switch readAttribute(application, attribute) {
    // One that does not say whether it is on is left alone.
    case .unreadable: return false
    case .value(let isOn) where (isOn as? NSNumber)?.boolValue == true: return true
    case .value, .absent: break
    }
    // The answer is an error (-25208) although it takes effect, so it counts as on from here, whatever the app says next.
    AXUIElementSetAttributeValue(application, attribute as CFString, kCFBooleanTrue)
    let isFirst = used.withLock { used in
      defer { used[pid] = Use(start: processStart(of: pid)) }
      return used.isEmpty
    }
    if isFirst { watch() }
    return boolAttribute(application, attribute)
  }

  // Goes on while any app is left in this state.
  private static func watch() {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + checkSeconds) {
      for pid in used.withLock({ Array($0.keys) }) { turnOff(pid, ifIdleFor: idleSeconds) }
      if used.withLock({ !$0.isEmpty }) { watch() }
    }
  }

  // All in one step, for which a use that comes meanwhile waits: it then asks anew, and does not lose the page halfway.
  private static func turnOff(_ pid: pid_t, ifIdleFor seconds: TimeInterval) {
    used.withLock { used in
      guard let use = used[pid], Date().timeIntervalSince(use.at) >= seconds else { return }
      used[pid] = nil
      if let start = use.start, processStart(of: pid) == start {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, offSeconds)
        AXUIElementSetAttributeValue(application, attribute as CFString, kCFBooleanFalse)
      }
      forgetAsking(pid)
    }
  }

  // As the helper quits.
  static func turnOffAll() { for pid in used.withLock({ Array($0.keys) }) { turnOff(pid, ifIdleFor: 0) } }
}

// A page lies under a few containers of the window. Its content comes with it.
func hasPage(_ window: AXUIElement, until deadline: Date = Date().addingTimeInterval(pageSearchSeconds)) -> Bool { pageArea(in: window, until: deadline) != nil }

// More than a page that answers takes.
let pageSearchSeconds = 1.5

func pageArea(in window: AXUIElement, until deadline: Date) -> AXUIElement? {
  let connection = currentConnection()
  // Before each question, since a page can have thousands of parts and an app can answer slowly.
  func goesOn() -> Bool { Date() < deadline && connection?.stopCause == nil }
  var level = [window]
  for _ in 0..<12 {
    if let page = level.first(where: { goesOn() && stringAttribute($0, kAXRoleAttribute) == "AXWebArea" }) { return page }
    level = level.prefix(40).flatMap { goesOn() ? attribute($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] : [] }
    if level.isEmpty { return nil }
  }
  return nil
}
