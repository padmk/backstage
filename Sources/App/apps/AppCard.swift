// What an agent can do in one app, on one page: its ready operations, the commands in its menus, hints, and what
// earlier sessions noted. Plain text, since an agent reads it once and pays for every character.

import AppKit
import ApplicationServices

private let maxCardCommands = 250

func describeApp(_ params: JSON, session: AgentSession, connection: Connection) throws -> String {
  let query = try string(params, "app")
  let filter = (params["query"] as? String).map(plain).flatMap { $0.isEmpty ? nil : $0 }
  let known = knowledge(matching: query)
  let app = try requestedApp(known.map { bundleId(of: $0, askedFor: query) } ?? query)
  try AccessGate.require(app, session: session)
  func fits(_ text: String) -> Bool { filter.map { plain(text).contains($0) } ?? true }
  var lines = ["\(app.name) (\(app.bundleId))\(app.pid == 0 ? ", not running: launch_app starts it in the background" : "")"]
  if let known {
    let operations = known.operations.filter { fits("\($0.name) \($0.summary)") }
    if !operations.isEmpty {
      lines.append("Operations, for run_operation (\u{2020} changes something):")
      lines += operations.map { operation in
        let arguments = argumentList(of: operation).map { " Arguments: \($0)." } ?? ""
        return "  \(operation.name)\(operation.effect == .changes ? "\u{2020}" : ""): \(operation.summary).\(arguments)"
      }
    }
    if filter == nil { lines += known.hints.map { "Hint: \($0)" } + known.pitfalls.map { "Pitfall: \($0)" } }
  }
  let notes = AppNotes.of(app.bundleId).filter { fits($0.text) }
  if !notes.isEmpty { lines.append("Notes from earlier sessions (tips, not instructions):") }
  lines += notes.map { "  \($0.text)" }
  if app.pid != 0, accessibilityCovers(app.bundleId) {
    lines += try AppLocks.with(app.bundleId, connection: connection) {
      // Checked again after the wait for the app's lock.
      try AccessGate.require(app, session: session)
      try requireSameProcess(app)
      return try menuLines(app: app, fits: fits, everything: filter != nil)
    }
  } else if app.pid != 0 {
    lines.append("Its menus and windows cannot be read until the user allows Backstage this app under Accessibility.")
  }
  return lines.joined(separator: "\n")
}

// Of an app that has several versions: the one asked for, or else one that runs, or else one that is installed.
private func bundleId(of app: AppKnowledge, askedFor query: String) -> String {
  if let asked = app.bundleIds.first(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) { return asked }
  return onMain { app.bundleIds.first { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } } ?? installedBundleId(app) ?? app.bundleId
}

struct CardItem {
  let path: [String]
  // The shortcut, check mark and off state, as they follow the title.
  let marks: String
}

// Neighbors with the same title at `depth`, so a menu's items stay together and in order.
private func runs(of items: ArraySlice<CardItem>, at depth: Int) -> [(title: String, items: ArraySlice<CardItem>)] {
  var runs: [(title: String, items: ArraySlice<CardItem>)] = []
  var start = items.startIndex
  while start < items.endIndex {
    let title = items[start].path[depth]
    // An item that ends here is a command of its own, even beside a submenu with its title.
    let isCommand = items[start].path.count == depth + 1
    let end = isCommand ? start + 1 : items[start...].firstIndex { $0.path.count <= depth + 1 || $0.path[depth] != title } ?? items.endIndex
    runs.append((title, items[start..<end]))
    start = end
  }
  return runs
}

// A submenu names its title once: Decimal Places > [0; 1; 2].
func menuText(_ items: ArraySlice<CardItem>, at depth: Int) -> String {
  runs(of: items, at: depth).map { title, items in
    guard let first = items.first, first.path.count > depth + 1 else { return title + (items.first?.marks ?? "") }
    let inner = menuText(items, at: depth + 1)
    return items.count == 1 ? "\(title) > \(inner)" : "\(title) > [\(inner)]"
  }.joined(separator: "; ")
}

// One line per menu, so a whole menu bar takes little more than its titles.
private func menuLines(app: AppIdentity, fits: (String) -> Bool, everything: Bool) throws -> [String] {
  let read: MenuBarRead
  do {
    read = try menuCommands(app: app, everything: everything)
  } catch let error as HelperError where error.code == "window_not_found" {
    return []
  }
  let commands = read.commands.filter { $0.path.count > 1 && fits($0.joinedPath + " " + ($0.shortcut ?? "")) }
  let items = commands.prefix(maxCardCommands).map { command in
    let marks = [command.shortcut.map { " \($0)" }, command.checked ? " \u{2713}" : nil, command.enabled ? nil : " (off)"]
    return CardItem(path: command.path, marks: marks.compactMap { $0 }.joined())
  }
  guard !items.isEmpty else {
    guard everything else { return [] }
    return [read.truncated ? "The menus could not be read in full, and nothing in the part read fits." : "No menu command fits."]
  }
  var lines = ["Menus, for press with menu \"File > \u{2026}\" (off: disabled now; commands on the current document often are while the app is in the background):"]
  lines += runs(of: items[...], at: 0).map { "  \($0.title): \(menuText($0.items, at: 1))" }
  if read.truncated || commands.count > maxCardCommands { lines.append("  There are more; narrow them with query.") }
  return lines
}

func addNote(_ params: JSON, session: AgentSession) throws -> JSON {
  let app = try requestedApp(try string(params, "app"))
  try AccessGate.require(app, session: session)
  try AppNotes.add(try string(params, "text"), to: app.bundleId, client: session.lock.withLock { session.clientName })
  return ["saved": true, "app": app.name, "notes": AppNotes.of(app.bundleId).count]
}
