// The access rule as agents and other socket clients meet it, against the app built for tests in a temporary home: apps
// that are never available, and the client names the activity log keeps.

import Foundation
import Testing

private let neverAvailable = ["com.lastpass.LastPass", "com.apple.Passwords.MenuBarExtra", "app.foreverbeta.backstage"]

// One request on a connection of its own, as any process that reaches the socket sends it.
private func ask(_ home: TemporaryHome, _ method: String, _ params: Object, after hello: Object? = nil) throws -> Object {
  let socket = try RawSocket(home.socketPath)
  var replies = 0
  if let hello {
    socket.send(line(["id": 1, "method": "hello", "params": hello]))
    replies = 1
  }
  socket.send(line(["id": 2, "method": method, "params": params]))
  // Only lines that have ended: a read can stop inside a reply, and its first part is no reply.
  let lines = try until { () -> [String]? in
    let received = socket.received
    guard let end = received.lastIndex(of: "\n") else { return nil }
    let lines = received[..<end].split(separator: "\n").map(String.init)
    return lines.count > replies ? lines : nil
  }
  return try #require(parseLine(lines[replies]))
}

@Suite struct AccessTests {
  @Test func appsThatAreNeverAvailableStayOut() throws {
    let home = TemporaryHome()
    let helper = try RealHelper(home: home)
    for bundleId in neverAvailable {
      let listed = try ask(home, "list_apps", ["app": bundleId])
      let app = (listed["result"] as? Object)?["app"] as? Object
      #expect(app?["access"] as? String == "never_available", "\(bundleId): \(listed)")
    }
    withExtendedLifetime(helper) {}
  }

  @Test(arguments: [String(repeating: "agent-", count: 10_000) + "\n\u{1b}[2J", "settings", "You"])
  func theLogKeepsAShortCleanClientName(name: String) throws {
    let home = TemporaryHome()
    let helper = try RealHelper(home: home)
    _ = try ask(home, "get_window_state", ["app": "com.apple.finder"], after: ["client_name": name])
    let log = try String(contentsOfFile: home.path + "/decisions.jsonl", encoding: .utf8)
    let used = try #require(log.split(separator: "\n").compactMap { parseLine(String($0)) }.first { $0["decision"] as? String == "used" })
    let client = used["client"] as? String
    #expect(client != "settings")
    #expect((client?.count ?? 0) <= 40)
    #expect(!(client ?? "").contains("\u{1b}"))
    #expect(log.utf8.count < 1000)
    withExtendedLifetime(helper) {}
  }
}
