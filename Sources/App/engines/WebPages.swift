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

// Caps a local budget by the running request's own time left, so internal polling never outruns the caller.
func cappedDeadline(_ deadline: Date) -> Date {
  guard let left = currentConnection()?.timeLeftForWork else { return deadline }
  return min(deadline, Date().addingTimeInterval(max(0, left)))
}

func sleep(seconds: Double, until deadline: Date) {
  let remaining = min(seconds, deadline.timeIntervalSinceNow)
  if remaining > 0 { sleep(seconds: remaining) }
}

enum PageLookup {
  case found(AXUIElement)
  case absent
  // Stopped by the deadline or a cancelled request before finishing the search.
  case inconclusive
}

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
  var window = windows(of: application).first
  let deadline = cappedDeadline(Date().addingTimeInterval(window.map(isCoveredNow) == true ? coveredPageSeconds : pageSeconds))
  var refreshAt = Date().addingTimeInterval(0.25)
  while Date() < deadline, currentConnection()?.stopCause == nil {
    if window == nil || Date() >= refreshAt {
      window = windows(of: application).first
      refreshAt = Date().addingTimeInterval(0.25)
    }
    if let current = window {
      switch findPageArea(in: current, until: deadline) {
      case .found, .inconclusive: return
      case .absent:
        if windowNumber(of: current) == nil { window = nil }
      }
    }
    sleep(seconds: 0.05, until: deadline)
  }
}

private func waitForWebKit(in application: AXUIElement) {
  let deadline = cappedDeadline(Date().addingTimeInterval(webKitSeconds))
  var window = windows(of: application).first
  var refreshAt = Date().addingTimeInterval(0.25)
  while Date() < deadline, currentConnection()?.stopCause == nil {
    if window == nil || Date() >= refreshAt {
      window = windows(of: application).first
      refreshAt = Date().addingTimeInterval(0.25)
    }
    guard let current = window, holdsEmptyGroup(current, until: deadline) else { return }
    switch findPageArea(in: current, until: deadline) {
    case .found, .inconclusive: return
    case .absent:
      if windowNumber(of: current) == nil { window = nil }
      sleep(seconds: 0.03, until: deadline)
    }
  }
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
func hasPage(_ window: AXUIElement, until deadline: Date = Date().addingTimeInterval(pageSearchSeconds)) -> Bool {
  if case .found = findPageArea(in: window, until: deadline) { return true }
  return false
}

// More than a page that answers takes.
let pageSearchSeconds = 1.5

func pageArea(in window: AXUIElement, until deadline: Date) -> AXUIElement? {
  if case .found(let page) = findPageArea(in: window, until: deadline) { return page }
  return nil
}

func findPageArea(in window: AXUIElement, until deadline: Date) -> PageLookup {
  let limit = cappedDeadline(deadline)
  let connection = currentConnection()
  // Before each question, since a page can have thousands of parts and an app can answer slowly.
  func goesOn() -> Bool { Date() < limit && connection?.stopCause == nil }
  var level = [window]
  let maxDepth = 12
  for depth in 0..<maxDepth {
    for element in level {
      guard goesOn() else { return .inconclusive }
      if stringAttribute(element, kAXRoleAttribute) == "AXWebArea" { return .found(element) }
    }
    // The final depth is never scanned further, so fetching its children only wastes AX calls.
    guard depth + 1 < maxDepth else { return .absent }
    var next: [AXUIElement] = []
    for element in level.prefix(40) {
      guard goesOn() else { return .inconclusive }
      if let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] { next.append(contentsOf: children) }
    }
    if next.isEmpty { return .absent }
    level = next
  }
  return .absent
}

// Until the first response byte arrives Chromium can keep the old page with AXLoaded true.
// Its native reload button switches to Stop in custom content while the visible label stays Reload.
func browserShowsStop(in nodes: [TreeNode]) -> Bool {
  var toolbarDepth: Int?
  var pageDepth: Int?
  for node in nodes {
    if let depth = pageDepth, node.depth > depth { continue }
    pageDepth = nil
    if node.role == "AXWebArea" { pageDepth = node.depth; continue }
    if let depth = toolbarDepth, node.depth <= depth { toolbarDepth = nil }
    if node.role == kAXToolbarRole { toolbarDepth = node.depth; continue }
    guard toolbarDepth != nil, node.role == kAXButtonRole else { continue }
    if node.identifier == "ReloadButton", node.names.contains(where: isStopLoading) { return true }
    guard node.names.contains("Reload"), currentConnection()?.stopCause == nil,
          let data = attribute(node.element, "AXCustomContent") as? Data else { continue }
    if stopLoadingInCustomContent(data) { return true }
  }
  return false
}

private func isStopLoading(_ label: String) -> Bool {
  ["stop", "stop loading", "stop loading this page"].contains(label.lowercased())
}

func stopLoadingInCustomContent(_ data: Data) -> Bool {
  // Look only at strings. Never instantiate objects from another process's keyed archive.
  guard data.count <= 16_384, let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
        let objects = plist["$objects"] as? [Any] else { return false }
  return objects.compactMap { $0 as? String }.contains(where: isStopLoading)
}

// A browser with no loading signal can still report a focus change on the old page.
func reportNavigation(in state: inout JSON, loading: Bool, linkStillShown: Bool) {
  let focusMoved = linkStillShown && (state["updated"] as? [String])?.contains(where: { $0.contains(" Link ") && $0.contains(" focused") }) == true
    && state["added"] == nil && state["removed"] == nil
    && state["windows"] == nil && state["new_window"] == nil && state["reordered"] == nil && state["more_changes"] == nil
  guard loading || state["changed"] as? Bool == false || focusMoved else { return }
  let message = loading ? "The browser is still loading a page." : "The link may still be loading."
  let note = message + " Wait for the destination with wait_for before acting on the old page. Do not press again."
  state["settled"] = false
  state["note"] = [state["note"] as? String, note].compactMap { $0 }.joined(separator: " ")
}
