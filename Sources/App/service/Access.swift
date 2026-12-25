// Which apps agents may use: every app, except those that keep secrets or ask for a sign-in, a payment or a permission, and those
// the user excluded in the window. It lives in the helper, which holds the macOS permissions, so every client meets
// the same rule. It guards against mistakes, not against an agent with a shell, which can control the Mac without
// Backstage.

import AppKit
import HelperLink
import Synchronization

struct AppIdentity {
  let pid: pid_t
  let bundleId: String
  let name: String
  let processStart: ProcessStart?
  let path: String?
}

private let neverAvailable: Set<String> = Set([
  "com.apple.SecurityAgent", "com.apple.loginwindow", "com.apple.LocalAuthentication.UIAgent",
  "com.apple.Passwords", "com.apple.keychainaccess",
  // The Electrum wallet, whose bundle id is its bare name.
  "Electrum",
  // The windows in which macOS asks for a permission.
  "com.apple.tcc.AuthorizationPromptService", "com.apple.UserNotificationCenter", "com.apple.accessibility.universalAccessAuthWarn",
  // Asks whether an app may read the clipboard, in that app's own window.
  "com.apple.appkit.xpc.TrustedUIService",
  // Asks for the password of a server.
  "com.apple.NetAuthAgent",
].map { $0.lowercased() })

// Whole families too: Passwords has helpers such as its menu bar extra under its own prefix. Password managers,
// authenticators and wallets from other makers hold the same kind of secret; their ids are the makers' own, as
// Homebrew's casks record them. Bundle ids compare without case, as LaunchServices compares them.
private let neverAvailablePrefixes = [
  "com.apple.Passwords.", "com.apple.keychainaccess.", "com.apple.LocalAuthentication", "com.apple.AuthenticationServices",
  // What macOS puts into other apps' windows to sign in with Apple, to a store or a TV provider, and to pay.
  "com.apple.AuthKit", "com.apple.AMSUIAuthenticationViewService", "com.apple.AMSUIPaymentViewService", "com.apple.PassKit.PaymentAuthorization",
  "com.apple.VideoSubscriberAccount",
  "com.1password.", "com.agilebits.", "com.bitwarden.", "org.keepassxc.", "org.keepassx.", "com.hicknhacksoftware.MacPass",
  "me.proton.pass", "in.sinew.", "com.lastpass.", "com.keepersecurity.", "com.nordsec.nordpass", "com.sibersystems.roboform",
  "app.elpass.", "com.safeincloud.", "pw.buttercup.", "net.antelle.keeweb", "com.jumpcloud.pwm.",
  "com.dashlane.", "com.markmcguill.strongbox", "com.yubico.", "io.ente.auth",
  "com.ledger.", "com.sparrowwallet.", "io.trezor.", "ch.shiftcrypto.", "io.atomicwallet", "zksnacks.wasabiwallet",
  "io.bluewallet.", "org.bitcoin.", "org.bitcoinfoundation.",
].map { $0.lowercased() }

func isNeverAvailable(_ bundleId: String) -> Bool {
  let id = bundleId.lowercased()
  return neverAvailable.contains(id) || neverAvailablePrefixes.contains { id.hasPrefix($0) }
    || id == Bundle.main.bundleIdentifier?.lowercased() || id == Product.bundleIdentifier.lowercased()
}

// Whether agents may use an app right now, as list_apps reports it.
enum AppAccess: String {
  case allowed, excluded
  case neverAvailable = "never_available"
  // The user has not confirmed yet that agents may use every app, and it was not on the list from before.
  case unconfirmed
  // The settings cannot be read, so the user may have excluded it.
  case unknown
}

enum AccessGate {
  static func access(_ app: AppIdentity, settings: Preferences.AccessSettings? = nil) -> AppAccess {
    access(bundleId: app.bundleId, pid: app.pid, settings: settings)
  }

  static func access(bundleId: String, pid: pid_t, settings: Preferences.AccessSettings? = nil) -> AppAccess {
    if bundleId.isEmpty || isNeverAvailable(bundleId) || pid == getpid() { return .neverAvailable }
    let directories = Configuration.directories
    switch settings ?? Preferences.readAccessSettings() {
    case .unreadable:
      return .unknown
    case .missing:
      if !FileManager.default.fileExists(atPath: directories.approvalsPath) { return .allowed }
      return OpenAccess.earlierApps(in: directories).contains(bundleId) ? .allowed : .unconfirmed
    case .valid(let excluded, let isConfirmed, let allowsEveryApp):
      if excluded.contains(where: { $0.caseInsensitiveCompare(bundleId) == .orderedSame }) { return .excluded }
      if isConfirmed || allowsEveryApp { return .allowed }
      return OpenAccess.earlierApps(in: directories).contains(bundleId) ? .allowed : .unconfirmed
    }
  }

  static func require(_ app: AppIdentity, session: AgentSession) throws {
    let id = app.bundleId.isEmpty ? "no bundle id" : app.bundleId
    let name = readableAppName(app.name) ?? id
    switch access(app) {
    case .neverAvailable:
      throw HelperError(code: "not_allowed", message: "\(name) (\(id)) keeps secrets or asks for a sign-in, a payment or a permission, so agents never operate it. Leave that step to the user.")
    case .excluded:
      throw HelperError(code: "not_allowed", message: "The user excluded \(name) (\(id)) in Backstage. Do not use it another way; tell the user if the task needs it.")
    case .unknown:
      throw HelperError(code: "not_allowed", message: "Backstage cannot read its settings, so it does not know which apps the user excluded, and \(name) (\(id)) waits. Ask the user to correct or delete \(Configuration.directories.settingsPath).")
    case .unconfirmed:
      if AccessQuestion.askOnce() { DispatchQueue.main.async { showControlWindowBehind() } }
      throw HelperError(code: "not_confirmed", message: "Since an update agents may use every app, and the user has not confirmed that yet, so \(name) (\(id)) waits. Ask the user to open Backstage from the Dock and answer the question there, then try again.")
    case .allowed:
      break
    }
    let (firstUse, client) = session.lock.withLock { (session.usedApps.insert(app.bundleId).inserted, session.clientName) }
    LiveActivity.note(client: client, app: app)
    if firstUse { writeActivity(client: client, bundleId: app.bundleId, event: "used") }
  }
}

// Opens the window with the question once in a run of the app, however often agents ask meanwhile.
enum AccessQuestion {
  private static let asked = Mutex(false)

  static func askOnce() -> Bool {
    // A bare test build has no window to ask in.
    guard Bundle.main.bundleIdentifier != nil else { return false }
    return asked.withLock { asked in
      defer { asked = true }
      return !asked
    }
  }
}
