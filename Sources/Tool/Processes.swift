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

// How to run this command in a message: its name when that finds the installed one, otherwise its full path.
func commandHint() -> String {
  for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
    let candidate = "\(directory)/\(Product.commandName)"
    guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
    let resolved = (candidate as NSString).resolvingSymlinksInPath
    if resolved == installedCommandPath || resolved.hasSuffix("/" + Product.commandRelativePath) { return Product.commandName }
  }
  return FileManager.default.isExecutableFile(atPath: installedCommandPath) ? installedCommandPath : Product.commandName
}
