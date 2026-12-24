// `backstage call` runs one tool from a shell, for agents without MCP and for scripts, and `backstage tools` tells them
// what there is. Calls from one agent share a session, so the element numbers a call printed work in the next one.

import Darwin
import Foundation
import HelperLink

// MARK: Arguments

// `name=value` pairs, typed as the tool's schema says, or one JSON object, given as is or on stdin with `-`.
func callArguments(_ tool: ToolDefinition, _ given: [String], input: () -> Data) throws -> JSON {
  if given.count == 1, given[0] == "-" || given[0].hasPrefix("{") {
    let data = given[0] == "-" ? input() : Data(given[0].utf8)
    // try?: what is not JSON is reported below, in words that fit the command line.
    guard let object = try? JSONSerialization.jsonObject(with: data) as? JSON else {
      throw HelperFailure(code: "invalid_arguments", message: "The arguments are not a JSON object.")
    }
    return object
  }
  var arguments: JSON = [:]
  for pair in given {
    guard let split = pair.firstIndex(of: "="), split != pair.startIndex else {
      throw HelperFailure(code: "invalid_arguments", message: "\(pair): give arguments as name=value, or all of them as one JSON object.")
    }
    let key = String(pair[..<split])
    let value = String(pair[pair.index(after: split)...])
    arguments[key] = typed(value, by: tool.rule(for: key))
  }
  return arguments
}

// Text stays text; anything else is read as JSON, and what is not JSON is left for the argument check to name.
private func typed(_ value: String, by rule: JSON?) -> Any {
  let types = rule?["type"] as? [String] ?? (rule?["type"] as? String).map { [$0] } ?? ["string"]
  if types == ["string"] { return value }
  // try?: see above.
  return (try? JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed)) ?? value
}

// MARK: Session

// Programs that only pass a command on, so they are not who is calling.
private let passingOn: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "env", "timeout", "gtimeout", "time", "xargs", "nohup", "script", Product.commandName]

// Languages a script is written in. An agent's script is one of its commands, but an agent can be written in one too.
private let interpreters = ["python", "node", "ruby", "perl", "deno", "bun", "osascript", "make"]

struct CallingProcess: Equatable {
  let name: String
  let id: String

  fileprivate var passesOn: Bool { passingOn.contains(name) }
  fileprivate var isInterpreter: Bool { interpreters.contains { name.lowercased().hasPrefix($0) } }
}

private func processInfo(_ pid: pid_t) -> (process: CallingProcess, parent: pid_t)? {
  var info = kinfo_proc()
  var size = MemoryLayout<kinfo_proc>.stride
  var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
  guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
  let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  return (CallingProcess(name: name.hasPrefix("-") ? String(name.dropFirst()) : name, id: "\(pid)-\(info.kp_proc.p_starttime.tv_sec)"), info.kp_eproc.e_ppid)
}

private func ancestors() -> [CallingProcess] {
  var list: [CallingProcess] = []
  var pid = getppid()
  while pid > 1, let info = processInfo(pid) {
    list.append(info.process)
    pid = info.parent
  }
  return list
}

// The agent or terminal behind the shells and scripts this command was started through, from the nearest process up. An
// agent starts a new shell for each command, so the shell itself would make each call a session of its own, and a
// script's calls would not know the numbers the agent read before it. With nothing but scripts above, it is the
// outermost: an agent that is one itself, or a service.
func caller(among ancestors: [CallingProcess]) -> CallingProcess {
  let own = ancestors.filter { !$0.passesOn }
  guard let session = own.first(where: { !$0.isInterpreter }) ?? own.last else { return CallingProcess(name: "shell", id: "\(getuid())") }
  // A terminal's `login` says nothing about who works in it.
  return session.name == "login" ? CallingProcess(name: own[0].name, id: session.id) : session
}

// MARK: Commands

// Exit status: 0 for a reply, 1 for an error, 2 for a call that could not be made as written.
func callTool(_ given: [String], directories: Directories) -> Int32 {
  var rest = given
  var session: String?
  var out: String?
  func option(_ name: String) -> String? {
    guard let index = rest.firstIndex(of: name), index + 1 < rest.count else { return nil }
    let value = rest[index + 1]
    rest.removeSubrange(index...(index + 1))
    return value
  }
  session = option("--session")
  out = option("--out")
  func fail(_ text: String, status: Int32) -> Int32 {
    FileHandle.standardError.write(Data("\(text)\n".utf8))
    return status
  }
  guard let name = rest.first else { return fail("Give a tool: \(Product.commandName) call <tool> [name=value …]. \(Product.commandName) tools lists them.", status: 2) }
  guard let tool = toolsByName[name] else {
    return fail("Unknown tool: \(name)." + (replacedTools[name].map { " Use \($0)." } ?? " \(Product.commandName) tools lists them."), status: 2)
  }
  var arguments: JSON
  do {
    arguments = try callArguments(tool, Array(rest.dropFirst())) { FileHandle.standardInput.readDataToEndOfFile() }
  } catch {
    return fail(describe(error), status: 2)
  }
  arguments = readingNumbersAsText(name, arguments)
  do {
    if let problem = validateArguments(name, arguments) { return fail("invalid_arguments: \(problem)", status: 2) }
    // The output often goes through grep, which would hide that a read lists only what changed since the last one.
    if name == "get_window_state", arguments["full"] == nil { arguments["full"] = true }
    let caller = caller(among: ancestors())
    let client = ProcessInfo.processInfo.environment["CLAUDECODE"] == nil ? caller.name : "claude-code"
    let reply: JSON
    if let computer = arguments.removeValue(forKey: computerArgument) as? String {
      if let refusal = OpenAccess.refusal(of: computer, in: directories) { return fail(refusal, status: 1) }
      let remote = RemoteComputers(reached: [], generation: 0)
      defer { remote.closeForGood() }
      reply = try remote.call(computer, name, arguments, clientName: client, cancellation: RemoteCancellation())
    } else {
      let environment = ProcessInfo.processInfo.environment
      let helper = HelperClient(directories: directories, managesHelper: environment["HELPER_NO_START"] == nil, expectedBuild: appBuildOfOwnBundle(),
                                sessionId: "shell-\(session ?? caller.id)", clientName: { client })
      defer { helper.close() }
      reply = toolReply(name, try helper.request(name, arguments))
    }
    let status = try show(reply, out: out)
    // A plan that stopped has a reply all the same, and a script must not take it for done.
    return status == 0 && name == "run_actions" && planFailed(reply) ? 1 : status
  } catch {
    return fail(describe(error), status: 1)
  }
}

func planFailed(_ reply: JSON) -> Bool {
  let texts = (reply["content"] as? [JSON] ?? []).compactMap { $0["text"] as? String }
  // Another Mac's reply comes as text alone.
  return texts.contains { text in ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? JSON)?["failed"] != nil }
}

// Text goes to stdout, an error to stderr, and a picture into a file whose path is printed.
private func show(_ reply: JSON, out: String?) throws -> Int32 {
  let failed = reply["isError"] as? Bool == true
  for part in reply["content"] as? [JSON] ?? [] {
    if let text = part["text"] as? String {
      (failed ? FileHandle.standardError : FileHandle.standardOutput).write(Data("\(text)\n".utf8))
    } else if let encoded = part["data"] as? String, let data = Data(base64Encoded: encoded) {
      let path = out ?? NSTemporaryDirectory() + "backstage-\(UUID().uuidString.prefix(8).lowercased()).png"
      // A picture can show anything on the screen, so only the user may read it.
      guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
      }
      FileHandle.standardOutput.write(Data("\(path)\n".utf8))
    }
  }
  return failed ? 1 : 0
}

// The same guidance MCP clients get, then each tool with its arguments; with a name, that tool in full.
func toolGuide(_ name: String?) -> String? {
  if let name {
    guard let tool = toolsByName[name] else { return nil }
    let arguments = tool.allProperties.map { key, rule -> String in
      let type = (rule["enum"] as? [String])?.joined(separator: "|") ?? (rule["type"] as? [String])?.joined(separator: " or ") ?? rule["type"] as? String ?? ""
      return "  \(key)\(tool.required.contains(key) ? " (required)" : ""): \(type)" + ((rule["description"] as? String).map { ". \($0)" } ?? "")
    }
    return ([tool.name + ": " + tool.description] + arguments).joined(separator: "\n")
  }
  let list = tools.map { tool in
    "\(tool.name) \(tool.allProperties.map { tool.required.contains($0.0) ? $0.0 : "[\($0.0)]" }.joined(separator: " "))\n  \(tool.description)"
  }
  return ([serverInstructions, "Tools, for \(Product.commandName) call <tool> name=value …, such as \(Product.commandName) call press app=Notes name=\"New Note\". \(Product.commandName) tools <tool> explains its arguments."] + list).joined(separator: "\n\n")
}
