// What an app or a part of its window is made with: AppKit and SwiftUI need nothing of their own, while Chromium, WebKit, Qt,
// Flutter and apps made for the iPad do some things their own way. Whoever treats one of them otherwise asks here.

import AppKit
import Synchronization

// MARK: The app

private let chromiumApps = Mutex<[String: Bool]>([:])

// Chromium browsers keep their engine in a framework with helper apps inside it; Electron apps ship
// Electron Framework. AppKit apps are left alone: there the key records made the app report itself active.
func isChromiumApp(path: String?) -> Bool {
  guard let path else { return false }
  if let known = chromiumApps.withLock({ $0[path] }) { return known }
  let frameworks = path + "/Contents/Frameworks"
  // Frameworks that cannot be listed count as not Chromium's, which only leaves out the key records.
  let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks)) ?? []
  let found = names.contains("Electron Framework.framework") || names.contains { name in
    name.hasSuffix(" Framework.framework")
      && FileManager.default.fileExists(atPath: "\(frameworks)/\(name)/Versions/Current/Helpers")
  }
  chromiumApps.withLock { $0[path] = found }
  return found
}

// Flutter draws its window itself, and only its picture is used.
func isFlutterApp(path: String?) -> Bool { path.map { FileManager.default.fileExists(atPath: $0 + "/Contents/Frameworks/FlutterMacOS.framework") } ?? false }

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

// MARK: An element

enum PageEngine { case chromium, webKit }

// What draws the page the element is in; nil for one that is in none. Only Chromium gives its elements a number of its own.
func pageEngine(of element: AXUIElement) -> PageEngine? {
  if case .value = readAttribute(element, "ChromeAXNodeId") { return .chromium }
  if case .value = readAttribute(element, "AXDOMIdentifier") { return .webKit }
  return nil
}

// Qt names its elements by the classes they are in, from the application down.
func isQtElement(_ element: AXUIElement, named type: String = "") -> Bool {
  stringAttribute(element, kAXIdentifierAttribute).map { $0.hasPrefix("QApplication.") && ($0.hasSuffix(type)) } ?? false
}
