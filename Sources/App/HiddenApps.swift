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

enum Interface: CaseIterable {
  case swiftUI, iPad, webKit, qt

  // How the libraries end that bring it. Safari's program names only a library of its own.
  var libraries: [String] {
    switch self {
    case .swiftUI: ["/SwiftUI"]
    case .iPad: ["/UIKit"]
    case .webKit: ["/WebKit", "/Safari"]
    case .qt: ["/QtGui", "/QtWidgets"]
    }
  }
}

private let interfaces = Mutex<[String: Set<Interface>]>([:])
private let mostFrameworks = 60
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

// What the app or a framework it brings along is linked with. One that cannot be read counts as with none.
func interfaces(path: String?) -> Set<Interface> {
  guard let path else { return [] }
  if let known = interfaces.withLock({ $0[path] }) { return known }
  let frameworks = path + "/Contents/Frameworks"
  // try?: most apps without frameworks have no such folder.
  let names = ((try? FileManager.default.contentsOfDirectory(atPath: frameworks)) ?? []).prefix(mostFrameworks)
  let files = [Bundle(path: path)?.executablePath].compactMap { $0 } + names.compactMap { name in
    name.hasSuffix(".framework") ? "\(frameworks)/\(name)/\(name.dropLast(".framework".count))" : name.hasSuffix(".dylib") ? "\(frameworks)/\(name)" : nil
  }
  let libraries = files.flatMap(linkedLibraries(of:))
  let found = Set(Interface.allCases.filter { kind in libraries.contains { library in kind.libraries.contains { library.hasSuffix($0) } } })
  interfaces.withLock { $0[path] = found }
  return found
}

private let machMagic: UInt32 = 0xFEED_FACF
private let fatMagic: UInt32 = 0xCAFE_BABE
private let mostCommandBytes = 1 << 20
private let headerSize = 32

// The libraries a program names in its header; of a universal one those of its first part, since the parts differ in the
// processor alone.
func linkedLibraries(of path: String) -> [String] {
  guard let file = FileHandle(forReadingAtPath: path) else { return [] }
  // Nothing was written, so a failing close loses nothing.
  defer { try? file.close() }
  func read(_ count: Int, at offset: UInt64) -> Data {
    // try?: a file that ends earlier or cannot be read has no header here.
    guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: count) else { return Data() }
    return data
  }
  func number(_ data: Data, _ offset: Int, bigEndian: Bool = false) -> UInt32 {
    guard data.count >= offset + 4 else { return 0 }
    let bytes = data.dropFirst(offset).prefix(4)
    return (bigEndian ? Array(bytes) : bytes.reversed()).reduce(0) { $0 << 8 | UInt32($1) }
  }
  var start: UInt64 = 0
  var header = read(headerSize, at: 0)
  if number(header, 0, bigEndian: true) == fatMagic {
    // Each part is described by its processor, offset, size and alignment, after the magic number and the count.
    start = UInt64(number(header, 16, bigEndian: true))
    header = read(headerSize, at: start)
  }
  guard number(header, 0) == machMagic else { return [] }
  let commands = read(min(Int(number(header, 20)), mostCommandBytes), at: start + UInt64(headerSize))
  var libraries: [String] = []
  var offset = 0
  while offset + 12 <= commands.count {
    let kind = number(commands, offset), size = Int(number(commands, offset + 4))
    guard size >= 8, offset + size <= commands.count else { break }
    // A needed, optional, passed on or late library.
    if [0xC, 0x8000_0018, 0x8000_001F, 0x20].contains(kind) {
      let name = Int(number(commands, offset + 8))
      if name < size { libraries.append(String(decoding: commands.dropFirst(offset + name).prefix(size - name).prefix { $0 != 0 }, as: UTF8.self)) }
    }
    offset += size
  }
  return libraries
}
