// Running other programs, and naming this command and its app in messages.

import Foundation
import HelperLink

struct ProcessOutput {
  let status: Int32
  let output: String
  let errors: String
}

// How long a program told to stop has before it is killed, and to be gone after that.
private let terminateGraceSeconds: TimeInterval = 2
private let killGraceSeconds: TimeInterval = 2
// How long the output may stay open after the program ended, as when a process it started keeps it.
private let outputGraceSeconds: TimeInterval = 2

// Runs a program to its end, with a time limit, and fails with its error output when it does not succeed. One that
// overruns is stopped, with SIGKILL when it ignores SIGTERM, and every wait has an end, so a program that hangs, or a
// process it started that keeps its output open, cannot hold the command.
@discardableResult
// `start` runs the given function, which starts the process, so a caller can decide in one step whether it starts.
func runProcess(_ path: String, _ arguments: [String], timeout: TimeInterval = 180, allowFailure: Bool = false,
                start: (() throws -> Void) throws -> Void = { try $0() }) throws -> ProcessOutput {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: path)
  process.arguments = arguments
  let output = Pipe()
  let errors = Pipe()
  process.standardOutput = output
  process.standardError = errors
  process.standardInput = FileHandle.nullDevice
  // Set before the start, so an end that comes at once is not missed.
  let finished = DispatchSemaphore(value: 0)
  process.terminationHandler = { _ in finished.signal() }
  try start { try process.run() }
  // Read while it runs, so a full pipe never blocks it.
  let outputReader = PipeReader(output.fileHandleForReading)
  let errorReader = PipeReader(errors.fileHandleForReading)
  if finished.wait(timeout: .now() + timeout) == .timedOut {
    process.terminate()
    if finished.wait(timeout: .now() + terminateGraceSeconds) == .timedOut {
      // Only while Foundation has not reaped it, so the pid still names this program.
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      _ = finished.wait(timeout: .now() + killGraceSeconds)
    }
    throw HelperFailure(code: nil, message: "\(path) did not finish in time.")
  }
  let drained = DispatchTime.now() + outputGraceSeconds
  guard let outputData = outputReader.data(by: drained), let errorData = errorReader.data(by: drained) else {
    throw HelperFailure(code: nil, message: "\(path) ended, but a process it started kept its output open.")
  }
  let result = ProcessOutput(status: process.terminationStatus, output: String(decoding: outputData, as: UTF8.self),
                             errors: String(decoding: errorData, as: UTF8.self))
  if result.status != 0, !allowFailure {
    let detail = (result.errors.isEmpty ? result.output : result.errors).trimmingCharacters(in: .whitespacesAndNewlines)
    throw HelperFailure(code: nil, message: "\(path) failed: \(detail.prefix(2000))")
  }
  return result
}

// The bundle this command runs from: .../Backstage.app/Contents/Helpers/backstage, links resolved.
func ownBundlePath() -> String? {
  let executable = ((Bundle.main.executablePath ?? CommandLine.arguments[0]) as NSString).resolvingSymlinksInPath
  let bundle = ((executable as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
  let app = (bundle as NSString).deletingLastPathComponent
  guard app.hasSuffix(".app"), executable.hasSuffix("/" + Product.commandRelativePath) else { return nil }
  return app
}

// The build of the app next to this command, read once, when the command starts. A bare build outside a bundle
// has none and does not check builds.
func appBuildOfOwnBundle() -> String? {
  ownBundlePath().flatMap { buildIdentity(ofExecutableAt: $0 + "/Contents/MacOS/" + Product.appExecutableName) }
}

// The installed app whose build and command a running session follows. Tests of builds and handoffs, which set
// HELPER_TEST_HOME, name a bundle of their own with HELPER_TEST_INSTALLED_APP.
var installedAppPath: String {
  let environment = ProcessInfo.processInfo.environment
  if environment["HELPER_TEST_HOME"] != nil, let path = environment["HELPER_TEST_INSTALLED_APP"] { return path }
  return Product.installedAppPath
}

var installedCommandPath: String { installedAppPath + "/" + Product.commandRelativePath }

// How to run this command in a message, such as `setup` after an upgrade, which must run from this build: its name
// when the first one on PATH leads to this very command, otherwise its full path. A bare build outside a bundle
// points at the installed command instead.
func commandHint() -> String {
  let searchPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
  guard let own = ownBundlePath().map({ $0 + "/" + Product.commandRelativePath }) else {
    for directory in searchPath.split(separator: ":") {
      let candidate = "\(directory)/\(Product.commandName)"
      guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
      let resolved = (candidate as NSString).resolvingSymlinksInPath
      if resolved == installedCommandPath || resolved.hasSuffix("/" + Product.commandRelativePath) { return Product.commandName }
    }
    return FileManager.default.isExecutableFile(atPath: installedCommandPath) ? installedCommandPath : Product.commandName
  }
  return commandHint(own: own, searchPath: searchPath)
}

func commandHint(own: String, searchPath: String) -> String {
  // The shell runs the first one it finds, so only that one counts.
  for directory in searchPath.split(separator: ":") {
    let candidate = "\(directory)/\(Product.commandName)"
    guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
    return leads(candidate, to: own) ? Product.commandName : own
  }
  return own
}

// Homebrew puts a short script on PATH (`bin.write_exec_script`) that execs the command in its Cellar by its full
// path, rather than a link; a link or such a script leads to `own` when its target, links resolved, is `own`.
private let maxWrapperBytes = 4096

func leads(_ candidate: String, to own: String) -> Bool {
  let resolve = { (path: String) in (path as NSString).resolvingSymlinksInPath }
  if resolve(candidate) == resolve(own) { return true }
  guard let handle = FileHandle(forReadingAtPath: candidate) else { return false }
  defer { try? handle.close() } // try?: the file was only read; a failed close loses nothing.
  // try?: a file that cannot be read is no wrapper of this command.
  guard let data = try? handle.read(upToCount: maxWrapperBytes + 1), data.count <= maxWrapperBytes,
    let text = String(data: data, encoding: .utf8), text.hasPrefix("#!") else { return false }
  return text.split(separator: "\n").contains { line in
    let words = line.trimmingCharacters(in: .whitespaces)
    guard words.hasPrefix("exec ") else { return false }
    let target = words.dropFirst("exec ".count).split(separator: "\"", omittingEmptySubsequences: false)
    return target.count >= 3 && target[0].trimmingCharacters(in: .whitespaces).isEmpty && resolve(String(target[1])) == resolve(own)
  }
}
