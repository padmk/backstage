// Short notes agents leave about an app: what worked there and what to avoid. The next agent gets them with the app's
// description, as data from an earlier session, and the user sees and removes them in the window.

import Foundation
import HelperLink
import Synchronization

struct AppNote: Codable, Equatable, Identifiable {
  var id = UUID()
  let text: String
  let client: String?
  let time: Date
}

enum AppNotes {
  static let maxPerApp = 8
  static let maxLength = 300
  private static let maxApps = 200
  private static let lock = Mutex(())
  private static var path: String { Configuration.directories.config + "/app-notes.json" }

  // Fails when there are notes that cannot be read, so a change never writes over them.
  private static func read() throws -> [String: [AppNote]] {
    guard FileManager.default.fileExists(atPath: path) else { return [:] }
    do {
      return try JSONDecoder().decode([String: [AppNote]].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    } catch {
      throw HelperError(code: "store_failed", message: "The notes in \(path) cannot be read, so nothing was changed: \(error.localizedDescription)")
    }
  }

  private static func write(_ notes: [String: [AppNote]]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try writePrivateFile(encoder.encode(notes), to: path)
  }

  static var all: [String: [AppNote]] {
    // try?: notes that cannot be read only go unshown.
    lock.withLock { _ in (try? read()) ?? [:] }
  }

  static func of(_ bundleId: String) -> [AppNote] { all[bundleId] ?? [] }

  // One line per note. The oldest makes room for a new one, and the same text again only moves to the end.
  static func add(_ text: String, to bundleId: String, client: String?) throws {
    let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard !line.isEmpty, line.utf16.count <= maxLength else {
      throw HelperError(code: "invalid_arguments", message: "A note is 1 to \(maxLength) characters on one line.")
    }
    try lock.withLock { _ in
      var notes = try read()
      guard notes[bundleId] != nil || notes.count < maxApps else {
        throw HelperError(code: "store_failed", message: "There are notes on \(maxApps) apps already. The user can remove some in the Backstage window.")
      }
      let others = (notes[bundleId] ?? []).filter { $0.text != line }
      notes[bundleId] = others.suffix(maxPerApp - 1) + [AppNote(text: line, client: client, time: Date())]
      try write(notes)
    }
  }

  static func remove(_ id: UUID, from bundleId: String) throws {
    try lock.withLock { _ in
      var notes = try read()
      let rest = (notes[bundleId] ?? []).filter { $0.id != id }
      notes[bundleId] = rest.isEmpty ? nil : rest
      try write(notes)
    }
  }
}
