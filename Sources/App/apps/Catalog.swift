// What the helper knows about well-known apps: ready operations through each app's official automation
// surface, hints for working in its window, and known pitfalls. See docs/app-knowledge.md.

import AppKit

enum ArgumentKind: String, Sendable {
  case string, integer, boolean
}

struct Argument: Sendable {
  let name: String
  let kind: ArgumentKind
  let required: Bool
  let description: String
  var allowed: [String]? = nil
  var minimum: Int? = nil
  var maximum: Int? = nil
}

enum Effect: String, Sendable {
  case reads, changes
}

struct Operation: Sendable {
  let name: String
  let summary: String
  let effect: Effect
  let arguments: [Argument]
  let run: @Sendable (JSON) throws -> JSON
}

struct AppKnowledge: Sendable {
  let bundleId: String
  // Other apps that answer the same scripting, such as an older version under another bundle id.
  var otherBundleIds: [String] = []
  let name: String
  // Operations send Apple events to the app itself, so it has to run; it is started hidden when it does not.
  var scripted = false
  // Whether an operation sends Apple events and so needs the app running; one that reads the app's data does not.
  var usesScripting: @Sendable (String) -> Bool = { _ in true }
  let summary: String
  var hints: [String] = []
  var pitfalls: [String] = []
  var operations: [Operation] = []

  var bundleIds: [String] { [bundleId] + otherBundleIds }
}

let appCatalog: [AppKnowledge] = [
  notesKnowledge, remindersKnowledge, calendarKnowledge, contactsKnowledge, mailKnowledge, messagesKnowledge, settingsKnowledge,
  shortcutsKnowledge, musicKnowledge, finderKnowledge, pagesKnowledge, numbersKnowledge, photosKnowledge, homeKnowledge, whatsAppKnowledge, bearKnowledge, telegramKnowledge, discordKnowledge,
] + chromiumKnowledge

func knowledge(forBundleId bundleId: String) -> AppKnowledge? {
  appCatalog.first { $0.bundleIds.contains(bundleId) }
}

func knowledge(matching query: String) -> AppKnowledge? {
  let lowered = query.lowercased()
  return appCatalog.first { $0.bundleIds.contains { $0.lowercased() == lowered } || $0.name.lowercased() == lowered }
}

// The lines get_window_state adds under its header for an app with a definition.
func knowledgeLines(forBundleId bundleId: String) -> [String] {
  let notes = AppNotes.of(bundleId).map { "note from an earlier session: \($0.text)" }
  guard let app = knowledge(forBundleId: bundleId) else { return notes }
  let operations = app.operations.isEmpty ? [] : [
    "hint: Faster than the window: run_operation (\(app.operations.map(\.name).joined(separator: ", "))). describe_app gives their arguments.",
  ]
  return operations + app.hints.map { "hint: \($0)" } + app.pitfalls.map { "pitfall: \($0)" } + notes
}

// Refuses unknown, missing and mistyped arguments, so an operation receives only what it declares.
// A refused argument comes back with the operation's whole argument list, so the agent can fix the call at once.
func validated(_ arguments: Any?, for operation: Operation) throws -> JSON {
  do {
    return try checkedArguments(arguments, for: operation)
  } catch let error as HelperError where error.code == "invalid_arguments" {
    throw HelperError(code: error.code, message: "\(error.message) \(usage(of: operation))")
  }
}

func usage(of operation: Operation) -> String {
  argumentList(of: operation).map { "\(operation.name) takes: \($0)." } ?? "\(operation.name) takes no arguments."
}

func argumentList(of operation: Operation) -> String? {
  guard !operation.arguments.isEmpty else { return nil }
  return operation.arguments.map { argument in
    let kind = argument.allowed.map { $0.joined(separator: "|") } ?? argument.kind.rawValue
    return "\(argument.name) (\(kind)\(argument.required ? ", required" : "")): \(argument.description)"
  }.joined(separator: "; ")
}

private func checkedArguments(_ arguments: Any?, for operation: Operation) throws -> JSON {
  let given: JSON
  if arguments == nil {
    given = [:]
  } else if let object = arguments as? JSON {
    given = object
  } else {
    throw HelperError(code: "invalid_arguments", message: "arguments must be an object.")
  }
  let declared = Dictionary(uniqueKeysWithValues: operation.arguments.map { ($0.name, $0) })
  // app_id is set by the helper, never taken from a request.
  for key in given.keys where declared[key] == nil {
    throw HelperError(code: "invalid_arguments", message: "\(operation.name) takes no argument \(key).")
  }
  for argument in operation.arguments {
    guard let value = given[argument.name], !(value is NSNull) else {
      if argument.required { throw HelperError(code: "invalid_arguments", message: "\(argument.name) is required.") }
      continue
    }
    switch argument.kind {
    case .string:
      guard let text = value as? String else { throw HelperError(code: "invalid_arguments", message: "\(argument.name) must be a string.") }
      if let allowed = argument.allowed, !allowed.contains(text) {
        throw HelperError(code: "invalid_arguments", message: "\(argument.name) must be one of \(allowed.joined(separator: ", ")).")
      }
    case .integer:
      guard let number = value as? Int, CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID() else {
        throw HelperError(code: "invalid_arguments", message: "\(argument.name) must be a whole number.")
      }
      if let minimum = argument.minimum, number < minimum { throw HelperError(code: "invalid_arguments", message: "\(argument.name) must be at least \(minimum).") }
      if let maximum = argument.maximum, number > maximum { throw HelperError(code: "invalid_arguments", message: "\(argument.name) must be at most \(maximum).") }
    case .boolean:
      guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else {
        throw HelperError(code: "invalid_arguments", message: "\(argument.name) must be true or false.")
      }
    }
  }
  // A null says no more than leaving the argument out.
  return given.filter { !($0.value is NSNull) }
}

func knownOperation(_ params: JSON) throws -> (app: AppKnowledge, operation: Operation) {
  let query = try string(params, "app")
  let name = try string(params, "operation")
  guard let app = knowledge(matching: query) else {
    throw HelperError(code: "unknown_app", message: "There is no definition for \(query). describe_app shows what else works in it.")
  }
  guard let operation = app.operations.first(where: { $0.name == name }) else {
    let names = app.operations.map(\.name)
    throw HelperError(code: "unknown_operation", message: "\(app.name) has no operation \(name)." + (names.isEmpty ? " It has hints only." : " It has: \(names.joined(separator: ", "))."))
  }
  return (app, operation)
}

// Resolves the app by its definition, then passes the same gate as every other tool. The operation is looked
// up in that app's catalog only, so an excluded app's operations are never reached through another.
func runOperation(_ params: JSON, session: AgentSession, connection: Connection) throws -> JSON {
  let (app, operation) = try knownOperation(params)
  let arguments = try validated(params["arguments"], for: operation)
  let target = try operationTarget(app)
  try AccessGate.require(target, session: session)
  try connection.throwIfStopped()
  // One request at a time per app, as for the window tools, also while an operation starts a closed app.
  var locked = target.bundleId
  for _ in 0..<3 {
    let outcome: JSON? = try AppLocks.with(locked, connection: connection) {
      // Resolved and checked again after the wait: an operation before this one may have started or quit the app,
      // and the user may have removed it from the list.
      let target = try operationTarget(app)
      // Another variant of the app (such as a newer Pages) started meanwhile: its lock is the one to hold.
      guard target.bundleId == locked else {
        locked = target.bundleId
        return nil
      }
      try AccessGate.require(target, session: session)
      if target.pid > 0 { try requireSameProcess(target) }
      // A change while the user works in the app could overwrite their edits or close their document.
      if operation.effect == .changes, target.pid > 0 { try waitForUser(in: target, connection: connection) }
      return try execute(operation, of: app, target: target, arguments: arguments, connection: connection)
    }
    if let outcome { return outcome }
  }
  throw HelperError(code: "action_failed", message: "\(app.name) kept switching between its versions while starting. Try again.")
}

private func execute(_ operation: Operation, of app: AppKnowledge, target: AppIdentity, arguments: JSON, connection: Connection) throws -> JSON {
  let view = UsersView.now()
  // An app started by the operation would show its windows above the user's other apps, so it starts hidden.
  let scripted = app.scripted && app.usesScripting(operation.name)
  let started = scripted && target.pid == 0 ? try startHidden(app, at: target.path) : nil
  // Runs after the operation whether it worked or not, so a started app never stays visible.
  let tidyUp = { () -> Bool in
    guard let pid = started?.processIdentifier ?? (target.pid > 0 ? target.pid : runningPid(target.bundleId)) else { return false }
    // Apple events can activate the app even on a read. One that just started can come forward a moment after the script has
    // returned, so it is watched for a second. A user who went to it meanwhile keeps the focus and the app as it is.
    var returned = view.restore(from: pid)
    for _ in 0..<(target.pid > 0 ? 0 : launchWatchChecks) where !view.isLeftToUser {
      sleep(seconds: launchWatchInterval)
      returned = view.restore(from: pid) || returned
    }
    // Some apps show themselves when they open a document. Nothing of the user's is in an app this started.
    if let started, !view.isLeftToUser, onMain({ !started.isHidden }) { _ = onMain { started.hide() } }
    return returned
  }
  var result: JSON
  do {
    // Nothing has acted yet: a failure here leaves no change.
    try requireGrant(for: operation.name, of: target.bundleId)
    // Starting the app took a moment, in which the user may have excluded it.
    if started != nil { try AccessGate.require(target, session: connection.session) }
    try connection.throwIfStopped()
  } catch {
    _ = tidyUp()
    throw error
  }
  do {
    // Operations that address the app by id get the one actually chosen.
    if scripted {
      view.noteScript()
      if operation.effect == .changes { try beginEffect() }
    }
    let run = { try operation.run(arguments.merging(["app_id": target.bundleId]) { $1 }) }
    let pid = started?.processIdentifier ?? target.pid, bundleId = target.bundleId
    // An app that is not running can be started by the operation, as open_pane does.
    result = try view.keptClear(of: { pid > 0 ? pid : runningPid(bundleId) }, run)
  } catch let error as HelperError where ["timeout", "interrupted"].contains(error.code) && operation.effect == .changes {
    // The child was running, so the change may have been made; a cancel before any work stays `cancelled`.
    _ = tidyUp()
    throw HelperError(code: "outcome_unknown", message: "\(error.message) The change may have been made. Read the state before trying again.")
  } catch let error as HelperError where error.code == "interrupted" {
    _ = tidyUp()
    throw HelperError(code: "cancelled", message: error.message)
  } catch {
    _ = tidyUp()
    throw error
  }
  if tidyUp() { result["focus_returned"] = true }
  result["operation"] = operation.name
  return result
}

// The running app when there is one, since that is the process the signer is checked on; otherwise the
// installed bundle, because operations do not need the app to run. With several bundle ids, a running one wins,
// then the first installed in the definition's order.
private func operationTarget(_ app: AppKnowledge) throws -> AppIdentity {
  let running = onMain {
    app.bundleIds.lazy.compactMap { id in NSRunningApplication.runningApplications(withBundleIdentifier: id).first { !$0.isTerminated } }.first
  }
  if let running, running.bundleIdentifier != nil { return identity(of: running, name: app.name) }
  guard let bundleId = installedBundleId(app), let url = onMain({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) }) else {
    throw HelperError(code: "app_not_found", message: "\(app.name) is not installed.")
  }
  return AppIdentity(pid: 0, bundleId: bundleId, name: app.name, processStart: nil, path: url.path)
}

func installedBundleId(_ app: AppKnowledge) -> String? {
  onMain { app.bundleIds.first { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } }
}

private func startHidden(_ app: AppKnowledge, at path: String?) throws -> NSRunningApplication {
  guard let path else { throw HelperError(code: "app_not_found", message: "\(app.name) is not installed.") }
  return try startAppHidden(at: path, name: app.name)
}


private let launchWatchChecks = 10
private let launchWatchInterval = 0.1

private func runningPid(_ bundleId: String) -> pid_t? {
  onMain { NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first { !$0.isTerminated }?.processIdentifier }
}

// MARK: Shared argument helpers

func optionalString(_ arguments: JSON, _ key: String) -> String? {
  guard let text = arguments[key] as? String, !text.isEmpty else { return nil }
  return text
}

// Which of these fields an update changes. An empty text empties a field; the ones in `kept` cannot be empty, so there it
// changes nothing.
func changedFields(_ names: [String], keptWhenEmpty kept: Set<String>, in arguments: JSON) -> [String] {
  names.filter { kept.contains($0) ? optionalString(arguments, $0) != nil : arguments[$0] is String }
}

func limit(_ arguments: JSON, default value: Int = 20) -> Int {
  arguments["limit"] as? Int ?? value
}

let limitArgument = Argument(name: "limit", kind: .integer, required: false, description: "Most items to return; default 20", minimum: 1, maximum: 200)
