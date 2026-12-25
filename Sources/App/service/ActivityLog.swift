// The local record of what agents used and what the user changed, which the Activity tab shows, and the names in it.

import Foundation
import HelperLink
import Synchronization

private let maxClientNameLength = 40
// Words clients use in their names that read as capitals, such as "codex-mcp-client".
private let acronyms: Set<String> = ["mcp", "cli", "ai", "api", "ide"]

private func printable(_ text: String) -> String {
  String(String.UnicodeScalarView(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }))
}

private func bounded(_ text: String) -> String {
  text.count > maxClientNameLength ? String(text.prefix(maxClientNameLength - 1)) + "…" : text
}

// The client names itself, so the name is kept to one short line in the Activity list and the menu.
func readableClientName(_ name: String?) -> String? {
  let words = printable(name ?? "").split(whereSeparator: { "-_ ".contains($0) })
  guard !words.isEmpty else { return nil }
  return bounded(words.map { acronyms.contains($0.lowercased()) ? $0.uppercased() : $0.prefix(1).uppercased() + $0.dropFirst() }
    .joined(separator: " "))
}

// An app's name as one short line without control characters, for messages agents read.
func readableAppName(_ name: String) -> String? {
  let line = printable(name).trimmingCharacters(in: .whitespaces)
  return line.isEmpty ? nil : bounded(line)
}

// The name a client gives in hello, as the session keeps it: one short line, read only this far. It cannot be
// the window's mark, or read as it in the Activity list.
func sessionClientName(_ value: Any?) -> String? {
  guard let raw = value as? String,
    let name = readableAppName(String(String.UnicodeScalarView(raw.unicodeScalars.prefix(4 * maxClientNameLength))))
  else { return nil }
  let shown = readableClientName(name)?.lowercased()
  let reserved = name.lowercased() == settingsClient || shown == ControlTexts.you.lowercased()
  return reserved ? nil : name
}

struct ActivityRecord: Identifiable, Equatable {
  let id: Int
  let time: Date?
  let bundleId: String
  let event: String
  let client: String?
}

// A record is a few hundred bytes; a longer line is not one the app wrote, and is skipped.
private let maxActivityRecordBytes = 4096

// The latest first, from the end of the log. Lines that do not parse are skipped.
func recentActivity(limit: Int) -> [ActivityRecord] {
  guard let handle = FileHandle(forReadingAtPath: Configuration.directories.decisionLogPath) else { return [] }
  // Closing a handle that was only read from loses nothing.
  defer { try? handle.close() }
  // A log whose size cannot be read is read from its start.
  let size = (try? handle.seekToEnd()) ?? 0
  let start = size - min(size, UInt64(limit * maxActivityRecordBytes))
  // The Activity tab shows no records rather than part of a log it could not read.
  guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return [] }
  // Reading from the middle of the file starts inside a record.
  let lines = data.split(separator: 0x0a).dropFirst(start > 0 ? 1 : 0).filter { $0.count <= maxActivityRecordBytes }
  let iso = Date.ISO8601FormatStyle()
  return lines.suffix(limit).reversed().enumerated().compactMap { index, line in
    // A line that is no record, such as one a full disk cut short, is skipped.
    guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? JSON,
      let bundleId = entry["app"] as? String, let event = entry["decision"] as? String
    else { return nil }
    // A timestamp that is not ISO-8601 is left absent rather than dropping the record.
    let time = (entry["time"] as? String).flatMap { try? iso.parse($0) }
    return ActivityRecord(
      id: index, time: time, bundleId: bundleId,
      event: event, client: entry["client"] as? String)
  }
}

// Connections log from their own threads; one lock keeps each record whole and in place.
private let activityLock = NSLock()

// Who changed a setting, as the Activity tab shows it. A client cannot name itself this (sessionClientName).
let settingsClient = "settings"

// The log keeps its newest records only: past this size it is cut back, in one rewrite, to the newest thousand
// that fit in half of it, so a write rarely costs more than an append.
let activityLogLimit = 200_000
private let keptRecords = 1000

private func trimActivityLog(at path: String) {
  guard let data = FileManager.default.contents(atPath: path) else { return }
  var kept: [Data] = []
  var bytes = 0
  for line in data.split(separator: 0x0a).reversed() where line.count <= maxActivityRecordBytes {
    guard kept.count < keptRecords, bytes + line.count + 1 <= activityLogLimit / 2 else { break }
    kept.append(Data(line) + [0x0a])
    bytes += line.count + 1
  }
  let staging = path + ".trim"
  guard FileManager.default.createFile(atPath: staging, contents: Data(kept.reversed().joined()), attributes: [.posixPermissions: 0o600]),
        rename(staging, path) == 0
  else {
    unlink(staging)
    return
  }
}

func writeActivity(client: String?, bundleId: String, event: String) {
  let entry: JSON = [
    "time": Date().formatted(.iso8601), "client": client ?? NSNull(), "app": bundleId, "decision": event,
  ]
  let data: Data
  do {
    data = try JSONSerialization.data(withJSONObject: entry) + [0x0a]
  } catch {
    appLog.error("An activity record could not be encoded: \(error.localizedDescription, privacy: .public)")
    return
  }
  guard data.count <= maxActivityRecordBytes else {
    appLog.error("An activity record of \(data.count) bytes is longer than a record may be, so it was not written.")
    return
  }
  let path = Configuration.directories.decisionLogPath
  activityLock.lock()
  defer { activityLock.unlock() }
  if !FileManager.default.fileExists(atPath: path) {
    FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
  }
  guard let handle = FileHandle(forWritingAtPath: path) else {
    appLog.error("The activity log could not be opened for writing.")
    return
  }
  // Writes are not buffered, so a failed close loses nothing the write did not already report.
  defer { try? handle.close() }
  do {
    let size = try handle.seekToEnd()
    try handle.write(contentsOf: data)
    if size > activityLogLimit { trimActivityLog(at: path) }
  } catch {
    appLog.error("An activity record could not be written: \(error.localizedDescription, privacy: .public)")
  }
}

// What each connected agent did last, for the window's headline and the menu. Kept in memory only.
struct AgentUse: Equatable {
  let client: String?
  let bundleId: String
  let appName: String
  let time: Date
}

enum LiveActivity {
  // How long after its last request an agent still counts as working.
  static let workingSeconds = 8.0
  private static let last = Mutex<AgentUse?>(nil)

  static func note(client: String?, app: AppIdentity) {
    let use = AgentUse(client: client, bundleId: app.bundleId, appName: readableAppName(app.name) ?? app.bundleId, time: Date())
    last.withLock { $0 = use }
  }

  static var current: AgentUse? { last.withLock { $0 }.flatMap { Date().timeIntervalSince($0.time) < workingSeconds ? $0 : nil } }
}
