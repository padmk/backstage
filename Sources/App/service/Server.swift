// The Unix socket server: one reader and one worker queue per connection, so a request can be cancelled
// while another is running, and a closed connection ends its requests.

import AppKit
import HelperLink
import Synchronization

private let idleExitSeconds: TimeInterval = 120
// Bounds that keep one client from exhausting the helper: a frame no request needs (type_text takes 100,000
// characters), requests waiting on one connection, connections at once, and sessions kept for reconnecting.
private let maxQueuedRequests = 64
private let maxConnections = 64
private let maxSessions = 256
// Long enough for a client to reconnect and keep what the user decided.
private let detachedSessionSeconds: TimeInterval = 600

final class Connections: Sendable {
  private struct State {
    var count = 0
    var lastClosed = Date()
  }

  private let state = Mutex(State())

  // Takes a place for a new connection, or refuses one beyond the limit.
  func open() -> Bool {
    state.withLock { state in
      guard state.count < maxConnections else { return false }
      state.count += 1
      return true
    }
  }

  func closed() {
    state.withLock { state in
      state.count -= 1
      state.lastClosed = Date()
    }
  }

  var shouldExit: Bool {
    state.withLock { $0.count == 0 && Date().timeIntervalSince($0.lastClosed) > idleExitSeconds }
  }
}

let connections = Connections()

// The connections to stop before the app quits.
private let openConnections = Mutex<[ObjectIdentifier: Connection]>([:])

// A session id outlives a connection, so a reconnecting server keeps its element numbers. Held also while a session's
// count of connections changes.
private let sessions = Mutex<[String: AgentSession]>([:])

// The agents with a connection open now, by the names their clients give.
func connectedClients() -> [String] {
  let attached = sessions.withLock { $0.values.filter { $0.attachedConnections > 0 } }
  let names = attached.map { session in session.lock.withLock { session.clientName } }.map { readableClientName($0) ?? "An agent" }
  return Array(Set(names)).sorted()
}

func hasRegisteredSession(id: String) -> Bool {
  sessions.withLock { $0[id] != nil }
}

private func attachSession(id: String, ephemeral: Bool = false) -> AgentSession {
  sessions.withLock { sessions in
    // Past the limit, the sessions detached longest go first; attached ones stay.
    if sessions[id] == nil, sessions.count >= maxSessions {
      let detached = sessions.filter { $0.value.attachedConnections == 0 }.sorted { $0.value.detachedAt < $1.value.detachedAt }
      for (key, _) in detached.prefix(sessions.count - maxSessions + 1) { sessions.removeValue(forKey: key) }
    }
    let session = sessions[id] ?? AgentSession(isEphemeral: ephemeral)
    sessions[id] = session
    session.attachedConnections += 1
    return session
  }
}

private func detach(id: String, session: AgentSession) {
  sessions.withLock { sessions in
    session.attachedConnections -= 1
    session.detachedAt = Date()
    // An anonymous pre-hello session cannot be reattached by any client once detached.
    if session.isEphemeral, session.attachedConnections <= 0, sessions[id] === session {
      sessions.removeValue(forKey: id)
    }
  }
}

private func forgetDetachedSessions() {
  sessions.withLock { sessions in
    sessions = sessions.filter {
      $0.value.attachedConnections > 0 || Date().timeIntervalSince($0.value.detachedAt) < detachedSessionSeconds
    }
  }
}

final class Connection: Sendable {
  let descriptor: Int32
  // The reader and the worker both answer on this socket, so one reply is written whole before the next starts.
  let writeLock = NSLock()

  private struct State {
    var generation = 0
    var isClosed = false
    // The app is about to quit.
    var isQuitting = false
    var cancelHandlers: [UUID: @Sendable () -> Void] = [:]
    // Requests from the moment they are queued until they finish, those of them cancelled, and the one running now.
    var outstandingIds = Set<String>()
    var cancelledIds = Set<String>()
    var runningId: String?
    var runningDeadline: Date?
    // Set by the running request's first effect: from then on a stop leaves its outcome unknown.
    var effectBegan = false
    var effects = 0
    var queued = 0
    var currentSession: AgentSession
    var adoptedSession: (id: String, session: AgentSession)?
    var requestGeneration = 0
    // When the running request first brought each app forward while another app was in front.
    var activations: [pid_t: TimeInterval] = [:]

    // The connection closed, a cancel of all its requests came after the running one began, or the running one
    // was cancelled by its id.
    var isCancelled: Bool { isClosed || requestGeneration != generation || runningId.map(cancelledIds.contains) == true }

    // Why the running request must stop: the app quits, it was cancelled, or the deadline its client gave has passed.
    func stopCause(at now: Date) -> HelperError? {
      if isQuitting { return restartingError }
      if isCancelled { return HelperError(code: "cancelled", message: "The request was cancelled.") }
      if let runningDeadline, now >= runningDeadline { return expiredError }
      return nil
    }

    // The stop as the client must hear it: once an effect may have begun, whatever the request did stays done.
    func stopReason(at now: Date, progress: String? = nil) -> HelperError? {
      guard let cause = stopCause(at: now) else { return nil }
      guard effectBegan else { return cause }
      let done = progress.map { " after \($0)" } ?? " after the request had begun to act"
      return HelperError(code: "outcome_unknown", message: "Stopped (\(cause.code))\(done). Read the state before trying again.")
    }

    mutating func takeCancelHandlers() -> [@Sendable () -> Void] {
      defer { cancelHandlers.removeAll() }
      return Array(cancelHandlers.values)
    }
  }

  private let state: Mutex<State>

  var session: AgentSession { state.withLock { $0.currentSession } }

  // Registered from the start, so a client that never says hello counts as connected too.
  // The descriptor is nonblocking, so a reply's write can give up at its deadline; the reader waits with poll.
  init(descriptor: Int32) {
    self.descriptor = descriptor
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    let ownId = "connection-\(UUID().uuidString)"
    let own = attachSession(id: ownId, ephemeral: true)
    state = Mutex(State(currentSession: own, adoptedSession: (ownId, own)))
  }

  var registeredSessionId: String? { state.withLock { $0.adoptedSession?.id } }

  func adopt(sessionId: String) {
    let adopted = attachSession(id: sessionId)
    let released = state.withLock { state -> (id: String, session: AgentSession)? in
      state.currentSession = adopted
      // Closed meanwhile, the connection has given up the session it held, and gives up this one at once too.
      if state.isClosed { return (sessionId, adopted) }
      defer { state.adoptedSession = (sessionId, adopted) }
      return state.adoptedSession
    }
    if let released { detach(id: released.id, session: released.session) }
  }

  var isCancelled: Bool { state.withLock { $0.isCancelled } }

  // Why the running request must stop now, if it must: called while it waits and right before each effect, so a
  // request whose client has given up does nothing more.
  var stopReason: HelperError? { state.withLock { $0.stopReason(at: Date()) } }

  func throwIfStopped() throws {
    if let stopReason { throw stopReason }
  }

  // The stop itself (cancelled or expired), also after an effect began, for a caller that reports progress its own way.
  var stopCause: HelperError? { state.withLock { $0.stopCause(at: Date()) } }
  var effectBegan: Bool { state.withLock { $0.effectBegan } }
  // How many began, over all requests.
  var effects: Int { state.withLock { $0.effects } }

  // The check right before an effect, and the mark that one may have begun, in one step: a request stopped by now
  // does nothing, and one stopped later reports outcome_unknown. `progress` says what was done so far.
  func beginEffect(progress: String? = nil) throws {
    let stop = state.withLock { state -> HelperError? in
      if let stop = state.stopReason(at: Date(), progress: progress) { return stop }
      state.effectBegan = true
      state.effects += 1
      return nil
    }
    if let stop { throw stop }
  }

  func begin(generation captured: Int, id: String?, deadline: Date?) {
    state.withLock { state in
      state.requestGeneration = captured
      state.runningId = id
      state.runningDeadline = deadline
      state.effectBegan = false
      state.activations = [:]
    }
  }

  // Marks that the running request brought `pid` forward at `time` (system uptime) while another app was in front.
  // The first time counts: the user may have typed in the app after it, also when it later came forward again.
  func noteActivation(of pid: pid_t, at time: TimeInterval) {
    state.withLock { state in
      if state.activations[pid] == nil { state.activations[pid] = time }
    }
  }

  // Since when the app has been in front by the running request's doing; nil when it never brought it forward.
  func activation(of pid: pid_t) -> TimeInterval? { state.withLock { $0.activations[pid] } }

  // When the client gives up on the running request, if it said.
  var deadline: Date? { state.withLock { $0.runningDeadline } }

  // The time a child or a wait of the running request may take, leaving time for the reply; nil without a deadline.
  var timeLeftForWork: TimeInterval? { deadline.map { $0.timeIntervalSinceNow - replyReserveSeconds } }

  // Takes a place in this connection's queue, or refuses one beyond the limit.
  func enqueue(id: String?) -> Bool {
    state.withLock { state in
      guard state.queued < maxQueuedRequests else { return false }
      state.queued += 1
      if let id { state.outstandingIds.insert(id) }
      return true
    }
  }

  func finish(id: String?) {
    state.withLock { state in
      state.queued -= 1
      if let id {
        state.cancelledIds.remove(id)
        state.outstandingIds.remove(id)
      }
      state.runningId = nil
      state.runningDeadline = nil
      state.effectBegan = false
      state.activations = [:]
    }
  }

  var currentGeneration: Int { state.withLock { $0.generation } }

  // Runs the handler when the running request is cancelled, at once when it already is. The returned function
  // removes it.
  func onCancel(_ handler: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
    let id = UUID()
    let cancelledAlready = state.withLock { state -> Bool in
      if state.isCancelled || state.isQuitting { return true }
      state.cancelHandlers[id] = handler
      return false
    }
    if cancelledAlready { handler() }
    return { [weak self] in
      self?.state.withLock { _ = $0.cancelHandlers.removeValue(forKey: id) }
    }
  }

  func cancelRequests() {
    let handlers = state.withLock { state in
      state.generation += 1
      return state.takeCancelHandlers()
    }
    handlers.forEach { $0() }
  }

  // Ends the running request before the app quits, so that it puts back what it changed for a while.
  func stopForQuit() {
    let handlers = state.withLock { state in
      state.isQuitting = true
      return state.takeCancelHandlers()
    }
    handlers.forEach { $0() }
  }

  // One request: if it runs now, its waits end; if it is queued, it will not run. A request
  // that has already finished is not marked, so its id cannot cancel a later one. Requests run one at a time, so
  // the handlers registered belong to the running one, and they are taken in the same step as that check.
  func cancel(requestId: String) {
    let handlers = state.withLock { state -> [@Sendable () -> Void] in
      guard state.outstandingIds.contains(requestId) else { return [] }
      state.cancelledIds.insert(requestId)
      guard state.runningId == requestId else { return [] }
      return state.takeCancelHandlers()
    }
    handlers.forEach { $0() }
  }

  // Ends reads and writes on the socket; the reader then sees the end and closes the connection.
  func disconnect() { Darwin.shutdown(descriptor, SHUT_RDWR) }

  func close() {
    let (adopted, handlers) = state.withLock { state in
      state.isClosed = true
      defer { state.adoptedSession = nil }
      return (state.adoptedSession, state.takeCancelHandlers())
    }
    if let adopted { detach(id: adopted.id, session: adopted.session) }
    handlers.forEach { $0() }
  }
}

// One reply as one line. A reply that is not valid JSON, such as one with a number that is not finite, would raise in
// JSONSerialization and end the app; the client gets an error for that request instead.
func encodedReply(_ reply: JSON) -> Data {
  var data: Data
  do {
    guard JSONSerialization.isValidJSONObject(reply) else { throw HelperError(code: "outcome_unknown", message: "The reply is not valid JSON.") }
    data = try JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes])
  } catch {
    appLog.error("A reply could not be encoded: \(String(describing: error), privacy: .public)")
    // The id came parsed from the request, so it encodes.
    let fallback: JSON = ["id": reply["id"] ?? NSNull(),
                          "error": ["code": "outcome_unknown", "message": "The reply could not be encoded, so the request may or may not have worked. Read the state before trying again."]]
    data = jsonLine(fallback)
    data.removeLast()
  }
  data.append(0x0a)
  return data
}

// The longest a reply may take to reach its client.
private let replyWriteSeconds: TimeInterval = 10

private func write(_ reply: JSON, to connection: Connection) {
  _ = sendReply(reply, to: connection)
}

// Writes one reply whole, before the next one starts, by a deadline: a client that stops reading is disconnected, so
// it holds up neither this connection's worker nor a restart. Returns whether the reply was written.
func sendReply(_ reply: JSON, to connection: Connection, within seconds: TimeInterval = replyWriteSeconds) -> Bool {
  let data = encodedReply(reply)
  let deadline = Date().addingTimeInterval(seconds)
  guard connection.writeLock.lock(before: deadline) else {
    connection.disconnect()
    return false
  }
  defer { connection.writeLock.unlock() }
  guard writeAll(connection.descriptor, data, deadline: deadline) else {
    connection.disconnect()
    return false
  }
  return true
}

// How many requests run now, so a restart for a new grant waits until none does. None starts once the restart is
// planned, so requests that keep coming cannot hold it off.
enum RequestActivity {
  private struct State {
    // Operations running, and their replies being written; a reply's write is bounded, so a client that stops
    // reading holds a restart up for at most replyWriteSeconds.
    var operations = 0
    var replies = 0
    var restartPlanned = false
  }

  private static let state = Mutex(State())

  // False once the app is about to restart: the request is not run.
  static func started() -> Bool {
    state.withLock { state in
      if state.restartPlanned { return false }
      state.operations += 1
      return true
    }
  }

  // The operation is done and its reply is on its way, in one step, so a restart never falls between the two.
  static func replying() {
    state.withLock { state in
      state.operations -= 1
      state.replies += 1
    }
  }

  // What a request that still runs leaves to be done after it, also while the app is about to restart. It has no reply.
  static func startedCleanup() { state.withLock { $0.operations += 1 } }
  static var isRestarting: Bool { state.withLock { $0.restartPlanned } }
  static func ended() { state.withLock { $0.operations -= 1 } }

  static func replied() { state.withLock { $0.replies -= 1 } }

  // True for the first caller only, so one restart waits however often it is asked for.
  static func planRestart() -> Bool {
    state.withLock { state in
      defer { state.restartPlanned = true }
      return !state.restartPlanned
    }
  }

  // Turns new requests away, stops those running and quits once they have ended. One that does not end in time is left
  // behind, before a client that waits for the app to be gone gives up.
  static func quitWhenEnded() {
    state.withLock { $0.restartPlanned = true }
    let running = openConnections.withLock { Array($0.values) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
      running.forEach { $0.stopForQuit() }
      let end = Date().addingTimeInterval(quitWaitSeconds)
      while !isIdle, Date() < end { Thread.sleep(forTimeInterval: 0.02) }
      DispatchQueue.main.async {
        quitHelper()
      }
    }
  }

  static var isIdle: Bool { state.withLock { $0.operations == 0 && $0.replies == 0 } }
}

// Less than the 10 s the command waits for the app to quit. An app that answers slowly takes seconds to get a window back.
private let quitWaitSeconds: TimeInterval = 8
let restartingError = HelperError(code: "restarting", message: "Backstage is restarting. Try again in a few seconds.")
let expiredError = HelperError(code: "expired", message: "The request waited too long and was not run.")
// Kept from a request's deadline for writing its reply.
let replyReserveSeconds: TimeInterval = 0.5

private let connectionKey = "connection"

// The connection whose request runs on this thread, so deep waits such as a script child can end when the
// request is cancelled or out of time without every caller passing it down.
func currentConnection() -> Connection? { Thread.current.threadDictionary[connectionKey] as? Connection }

// Runs a request's work with its connection as the current one.
func withCurrentConnection<T>(_ connection: Connection, _ work: () throws -> T) rethrows -> T {
  Thread.current.threadDictionary[connectionKey] = connection
  defer { Thread.current.threadDictionary.removeObject(forKey: connectionKey) }
  return try work()
}

private func perform(_ request: JSON, generation: Int, connection: Connection) {
  let id = request["id"] ?? NSNull()
  let key = request["id"].map { "\($0)" }
  // Milliseconds since 1970.
  let deadline = (request["deadline"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
  connection.begin(generation: generation, id: key, deadline: deadline)
  defer { connection.finish(id: key) }
  let admitted = RequestActivity.started()
  let reply: JSON = withCurrentConnection(connection) {
    do {
      guard admitted else { throw restartingError }
      try connection.throwIfStopped()
      let params = request["params"] as? JSON ?? [:]
      let method = request["method"] as? String ?? ""
      if method == "hello", let sessionId = params["session_id"] as? String { connection.adopt(sessionId: sessionId) }
      return ["id": id, "result": try handle(method: method, params: params, connection: connection)]
    } catch let error as HelperError {
      return ["id": id, "error": ["code": error.code, "message": error.message]]
    } catch {
      return ["id": id, "error": ["code": "failed", "message": error.localizedDescription]]
    }
  }
  guard admitted else { return write(reply, to: connection) }
  let method = request["method"] as? String ?? ""
  let params = request["params"] as? JSON ?? [:]
  // Full list_apps and list_windows replies already observed systemDialogs and updated session.toldDialogs.
  let alreadyToldDialogs = reply["error"] == nil && (method == "list_windows" || (method == "list_apps" && params["app"] == nil))
  let told = alreadyToldDialogs ? reply : tellingSystemDialogs(in: reply, to: method, session: connection.session)
  RequestActivity.replying()
  defer { RequestActivity.replied() }
  write(told, to: connection)
}

private func serve(_ descriptor: Int32) {
  let connection = Connection(descriptor: descriptor)
  openConnections.withLock { $0[ObjectIdentifier(connection)] = connection }
  defer { openConnections.withLock { $0[ObjectIdentifier(connection)] = nil } }
  let worker = DispatchQueue(label: "connection-\(descriptor)")
  var pending = Data()
  var chunk = [UInt8](repeating: 0, count: 65536)
  while true {
    let count = read(descriptor, &chunk, chunk.count)
    if count < 0, errno == EAGAIN || errno == EINTR {
      var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      _ = poll(&ready, 1, -1)
      continue
    }
    if count <= 0 { break }
    pending.append(contentsOf: chunk[0..<count])
    if pending.count > maxFrameBytes, pending.firstIndex(of: 0x0a) == nil {
      write(["id": NSNull(), "error": ["code": "request_too_large", "message": "A request is larger than \(maxFrameBytes >> 20) MB, so the connection is closed."]], to: connection)
      break
    }
    while let newline = pending.firstIndex(of: 0x0a) {
      let line = Data(pending[pending.startIndex..<newline])
      pending = Data(pending[(newline + 1)...])
      guard line.count <= maxFrameBytes else {
        write(["id": NSNull(), "error": ["code": "request_too_large", "message": "A request is larger than \(maxFrameBytes >> 20) MB."]], to: connection)
        continue
      }
      // Answered as invalid_request; the parser's detail does not help a client fix it.
      guard let request = try? JSONSerialization.jsonObject(with: line) as? JSON else {
        write(["id": NSNull(), "error": ["code": "invalid_request", "message": "Not a JSON object."]], to: connection)
        continue
      }
      // Handled here rather than queued, because the worker may be busy with what is being cancelled.
      if request["method"] as? String == "cancel" {
        if let target = (request["params"] as? JSON)?["id"] {
          connection.cancel(requestId: "\(target)")
        } else {
          connection.cancelRequests()
        }
        continue
      }
      let generation = connection.currentGeneration
      guard connection.enqueue(id: request["id"].map { "\($0)" }) else {
        write(["id": request["id"] ?? NSNull(), "error": ["code": "busy", "message": "Too many requests are waiting on this connection. Wait for answers before sending more."]], to: connection)
        continue
      }
      let queued = SharedJSON(request)
      worker.async { perform(queued.value, generation: generation, connection: connection) }
    }
  }
  connection.close()
  // The descriptor closes after the worker finishes, so it cannot be reused while a reply is written.
  worker.async {
    close(descriptor)
    connections.closed()
  }
}

// The socket appears at `path` only once it accepts connections: it is bound and listening under a name of its own,
// then renamed into place, so a client that sees the file can connect.
private func listen(at path: String) -> Int32? {
  let directory = (path as NSString).deletingLastPathComponent
  // A directory that cannot be made fails the bind below, which reports it.
  try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  func address(_ path: String) -> sockaddr_un? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      buffer.copyBytes(from: Array(path.utf8) + [0])
    }
    return address
  }
  let size = socklen_t(MemoryLayout<sockaddr_un>.size)
  let staging = path + ".\(getpid())"
  guard var final = address(path), var staged = address(staging) else { return nil }
  // A socket nobody answers on was left by an earlier helper; a live one means this copy is not needed.
  let probe = socket(AF_UNIX, SOCK_STREAM, 0)
  let isLive = withUnsafePointer(to: &final) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, size) }
  }
  close(probe)
  if isLive == 0 { return nil }
  let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else { return nil }
  unlink(staging)
  let bound = withUnsafePointer(to: &staged) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, size) }
  }
  guard bound == 0, chmod(staging, 0o600) == 0, Darwin.listen(descriptor, 16) == 0, rename(staging, path) == 0 else {
    unlink(staging)
    close(descriptor)
    return nil
  }
  return descriptor
}

func startServer() {
  // A client that leaves during a reply must not end the helper for the other sessions.
  signal(SIGPIPE, SIG_IGN)
  guard let server = listen(at: Configuration.socketPath) else { exit(0) }
  StartedHidden.watch()
  HiddenSinceKey.watch()

  Thread.detachNewThread {
    while true {
      let client = accept(server, nil, nil)
      if client < 0 {
        sleep(seconds: 0.05)
        continue
      }
      var enabled: Int32 = 1
      setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
      guard connections.open() else {
        close(client)
        continue
      }
      Thread.detachNewThread { serve(client) }
    }
  }

  Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
    forgetDetachedSessions()
    // A window that waits for the screen to be unlocked is still to be put back.
    if connections.shouldExit, RequestActivity.isIdle, !isControlWindowOpen, !Preferences.keepsRunning {
      quitHelper()
    }
  }
}

// Leaves nothing behind: browsers get back the state they were in, and the next client starts the app anew.
func quitHelper() -> Never {
  ScreenReaderMode.turnOffAll()
  unlink(Configuration.socketPath)
  exit(0)
}
