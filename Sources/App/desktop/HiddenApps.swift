// What a hidden app cannot do. SwiftUI drops a sheet opened while its app is hidden and still counts it as open, so it
// does not come up later either and cannot be opened again (measured on macOS 27.3.1). One that is open already stays and
// works while the app is hidden, and AppKit's sheets come up all the same. An app made for the iPad (Catalyst) shows no
// sheet at all until it is shown, such as its welcome at the first start, and until then nothing of its window can be read.

import AppKit
import Synchronization

// The apps Backstage started hidden, by pid, and has not shown since.
enum StartedHidden {
  private static let pids = Mutex(Set<pid_t>())

  static func add(_ pid: pid_t) { pids.withLock { _ = $0.insert(pid) } }
  static func has(_ pid: pid_t) -> Bool { pids.withLock { $0.contains(pid) } }
  static func forget(_ pid: pid_t) -> Bool { pids.withLock { $0.remove(pid) != nil } }

  // Once the user shows such an app it is theirs, so one they hide later stays hidden. A pid passes to other apps.
  static func watch() {
    for name in [NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
      NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: nil) { notice in
        if let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { _ = forget(app.processIdentifier) }
      }
    }
  }
}

// The apps hidden or shown again since their window was last made the key one, by pid. Chromium keeps taking itself for the
// app in front then, so making its window key again changes nothing for it, and it drops every click (measured on Chrome for
// Testing 159, macOS 27.3.1).
enum HiddenSinceKey {
  private static let pids = Mutex(Set<pid_t>())

  static func add(_ pid: pid_t) { pids.withLock { _ = $0.insert(pid) } }
  static func forget(_ pid: pid_t) -> Bool { pids.withLock { $0.remove(pid) != nil } }

  static func watch() {
    let center = NSWorkspace.shared.notificationCenter
    // Both, since a window can be made key while its app is hidden.
    for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
      center.addObserver(forName: name, object: nil, queue: nil) { notice in
        if let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { add(app.processIdentifier) }
      }
    }
    center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { notice in
      if let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { _ = forget(app.processIdentifier) }
    }
  }
}

private let sheetTools: Set<String> = ["press", "press_key"]
// A page of WebKit takes keys only in a main window, which no window of a hidden app becomes.
private let keyTools: Set<String> = ["press_key", "type_text", "set_value"]

// Whether the action may need something a hidden app does not do.
func needsShownApp(_ tool: String, app: AppIdentity) -> Bool {
  let kinds = interfaces(path: app.path)
  if sheetTools.contains(tool), !kinds.isDisjoint(with: [.swiftUI, .iPad]) { return true }
  guard keyTools.contains(tool), kinds.contains(.webKit) else { return false }
  let application = AXUIElementCreateApplication(app.pid)
  return elementAttribute(application, kAXMainWindowAttribute) == nil && windows(of: application).first.map { hasPage($0) } == true
}

private let mostFrameParts = 40

// Whether the app's window has nothing in it but its buttons, as while a sheet waits for the app to be shown.
func holdsBackContent(_ app: NSRunningApplication) -> Bool {
  guard AXIsProcessTrusted(), let window = windows(of: AXUIElementCreateApplication(app.processIdentifier)).first else { return false }
  var parts = attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
  // Groups in groups are only the frame of what will be there.
  for _ in 0..<mostFrameParts {
    guard let part = parts.popLast() else { return true }
    switch stringAttribute(part, kAXRoleAttribute) {
    case kAXButtonRole where stringAttribute(part, kAXSubroleAttribute) != nil: continue
    case kAXGroupRole: parts += attribute(part, kAXChildrenAttribute) as? [AXUIElement] ?? []
    default: return false
    }
  }
  return false
}
