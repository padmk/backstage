// The dialogs macOS itself puts over everything: a crash notice, a permission, a sign-in. The processes that show them are
// never operated, since a permission is the user's to give, but an agent has to know that one is waiting. The notice that
// an app crashed asks for nothing, so that one alone can be put away.

import AppKit
import ApplicationServices
import HelperLink

private let noticeHost = "UserNotificationCenter"
private let startGateHost = "CoreServicesUIAgent"
// Window owners by name, as the window server gives them. Only the first also shows notices, so only it is read.
private let dialogHosts: Set<String> = [noticeHost, "AuthorizationPromptService", "SecurityAgent", "universalAccessAuthWarn", startGateHost, "NetAuthAgent", "coreautha",
                                        "LocalAuthenticationRemoteService"]

struct SystemDialog {
  let host: String
  let texts: [String]
  let buttons: [String]
  // Ignore, in a notice that an app crashed.
  let ignore: AXUIElement?

  var json: JSON {
    var entry: JSON = ["shown_by": host]
    if !texts.isEmpty { entry["text"] = texts.map { clamped($0) } }
    if !buttons.isEmpty { entry["buttons"] = buttons }
    let name = ignore.flatMap { stringAttribute($0, kAXTitleAttribute) }
    entry["note"] = name.map { "An app crashed. To put this notice away: press with app \"\(noticeHost)\" and name \"\($0)\"." }
      ?? "macOS asks the user something here, which only they answer. Tell them at once: it stays over their windows until they do."
    return entry
  }
}

func systemDialogs() -> [SystemDialog] {
  guard !isScreenLocked() else { return [] }
  let shown = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  var seen = Set<pid_t>()
  return shown.flatMap { info -> [SystemDialog] in
    guard let host = info[kCGWindowOwnerName as String] as? String, dialogHosts.contains(host), (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
          let pid = info[kCGWindowOwnerPID as String] as? pid_t, seen.insert(pid).inserted else { return [] }
    guard host == noticeHost, AXIsProcessTrusted() else { return [SystemDialog(host: host, texts: [], buttons: [], ignore: nil)] }
    let dialogs = windows(of: AXUIElementCreateApplication(pid)).map { window in
      let parts = attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
      let texts = parts.filter { stringAttribute($0, kAXRoleAttribute) == kAXStaticTextRole }.compactMap { stringAttribute($0, kAXValueAttribute) }
      let buttons = parts.compactMap { part -> (element: AXUIElement, title: String)? in
        guard stringAttribute(part, kAXRoleAttribute) == kAXButtonRole, let title = stringAttribute(part, kAXTitleAttribute) else { return nil }
        return (part, title)
      }
      let titles = buttons.map(\.title)
      // Reopen, Ignore, Report: the same places in every language.
      let isNotice = texts.contains { isCrashNotice($0, buttons: titles) }
      let ignore = isNotice ? buttons.first { stringAttribute($0.element, kAXIdentifierAttribute) == "action-button-2" }?.element : nil
      return SystemDialog(host: host, texts: texts, buttons: titles, ignore: ignore)
    }
    return dialogs.isEmpty ? [SystemDialog(host: host, texts: [], buttons: [], ignore: nil)] : dialogs
  }
}

// Requests of the command itself, which no agent reads.
private let untoldMethods: Set<String> = ["hello", "setup_permissions", "status", "request_permissions", "quit", "prepare_uninstall"]

// Records a full-list dialog observation on the session, including an empty result so a returning dialog is told again.
func recordSystemDialogs(_ dialogs: [SystemDialog], in session: AgentSession?) -> [JSON] {
  let shown = dialogs.map(\.json)
  if let session {
    let keys = Set(shown.map(dialogKey))
    session.lock.withLock { session.toldDialogs = keys }
  }
  return shown
}

// A dialog stays over the user's windows until somebody hears of it, so an agent is told with its next reply, whatever it
// asked for and whether that worked. Once for each, and again for one that comes back.
func tellingSystemDialogs(in reply: JSON, to method: String, session: AgentSession) -> JSON {
  guard !untoldMethods.contains(method) else { return reply }
  let shown = systemDialogs().map(\.json)
  let news = session.lock.withLock { () -> [JSON] in
    defer { session.toldDialogs = Set(shown.map(dialogKey)) }
    return shown.filter { !session.toldDialogs.contains(dialogKey($0)) }
  }
  return news.isEmpty ? reply : adding(news, to: reply)
}

private func dialogKey(_ dialog: JSON) -> String { ([dialog["shown_by"] as? String ?? ""] + (dialog["text"] as? [String] ?? [])).joined(separator: "\n") }

func adding(_ dialogs: [JSON], to reply: JSON) -> JSON {
  let line = dialogs.map { dialog in
    let text = (dialog["text"] as? [String] ?? []).joined(separator: " "), buttons = (dialog["buttons"] as? [String] ?? []).joined(separator: ", ")
    return "[Shown by macOS over everything (\(dialog["shown_by"] ?? "")): \(text.isEmpty ? "no text to read" : "\"\(text)\"")\(buttons.isEmpty ? "" : " Buttons: \(buttons).") \(dialog["note"] ?? "")]"
  }.joined(separator: "\n")
  if var error = reply["error"] as? JSON {
    error["message"] = "\(error["message"] ?? "")\n\(line)"
    return reply.merging(["error": error]) { $1 }
  }
  if let text = reply["result"] as? String { return reply.merging(["result": "\(text)\n\(line)"]) { $1 } }
  // list_apps and list_windows tell all of them anyway.
  guard var result = reply["result"] as? JSON, result["system_dialogs"] == nil else { return reply }
  if let tree = result["tree"] as? String { result["tree"] = "\(tree)\n\(line)" } else { result["system_dialogs"] = dialogs }
  return reply.merging(["result": result]) { $1 }
}

// Whether macOS asks the user before it opens something, which holds up the app until they answer.
func isStartGateShown() -> Bool { systemDialogs().contains { $0.host == startGateHost } }

func isNoticeHost(_ query: Any?) -> Bool { (query as? String)?.caseInsensitiveCompare(noticeHost) == .orderedSame }

// Presses Ignore in the crash notice and nothing else, whatever else this process may be asking.
func ignoreCrashNotice(params: JSON) throws -> JSON {
  guard OpenAccess.isConfirmed(in: Configuration.directories) else {
    throw HelperError(code: "not_confirmed", message: "The user has not confirmed in the Backstage window yet what agents may use.")
  }
  let name = try string(params, "name")
  let notices = systemDialogs().filter { $0.ignore != nil }
  guard let notice = notices.first, let button = notice.ignore, let title = stringAttribute(button, kAXTitleAttribute) else {
    throw HelperError(code: "not_allowed", message: "No crash notice shows. Permissions and sign-ins that macOS asks for are the user's to answer.")
  }
  guard plain(name) == plain(title) else {
    throw HelperError(code: "not_allowed", message: "Only \"\(title)\" can be pressed in a crash notice. Reports and permissions are the user's.")
  }
  let outcome = try performAXAction(button, kAXPressAction)
  guard outcome != .invalidUIElement else { throw HelperError(code: "not_found", message: "The notice went away before it was pressed.") }
  let deadline = Date().addingTimeInterval(2)
  while Date() < deadline {
    // The button itself, since another notice may go or come meanwhile.
    if case .unreadable(.invalidUIElement) = readAttribute(button, kAXRoleAttribute) { return ["delivery": "accessibility", "verified": true, "put_away": notice.texts.first ?? ""] }
    sleep(seconds: 0.05)
  }
  throw HelperError(code: "outcome_unknown", message: "The notice still shows (AX \(outcome.rawValue)).")
}

// The sentence alone would not do, since a permission prompt shows words of the app that asks. No prompt has the button that
// opens the app again, and that one is macOS's own.
func isCrashNotice(_ text: String, buttons: [String]) -> Bool {
  crashNotices.contains { notice in buttons.contains(notice.reopen) && notice.sentences.contains { fits(text, pattern: $0) } }
}

// A sentence with names in the places of the pattern, which are written "%@" or "%1$@".
func fits(_ text: String, pattern: String) -> Bool {
  let parts = pattern.replacing(/%(\d\$)?@/, with: "\u{0}").components(separatedBy: "\u{0}")
  guard parts.count > 1, let first = parts.first, let last = parts.last, text.hasPrefix(first), text.hasSuffix(last) else { return false }
  var rest = text.dropFirst(first.count)
  for part in parts.dropFirst().dropLast() {
    guard let found = rest.range(of: part) else { return false }
    rest = rest[found.upperBound...]
  }
  return rest.count > last.count
}

// How macOS says it in each of its languages, from the app that shows it.
private let crashNotices: [(reopen: String, sentences: [String])] = {
  let table = URL(fileURLWithPath: "/System/Library/CoreServices/Problem Reporter.app/Contents/Resources/Localizable.loctable")
  // Without the table no dialog counts as a crash notice, so all are left to the user.
  guard let data = try? Data(contentsOf: table), let languages = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
  let keys = ["%@ quit unexpectedly.", "%@ quit unexpectedly while using the %@ plug-in."]
  return languages.values.compactMap { $0 as? [String: Any] }.compactMap { language in
    (language["Reopen"] as? String).map { ($0, keys.compactMap { language[$0] as? String }) }
  }
}()
