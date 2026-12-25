// What the Backstage window shows, read from the activity log, macOS and the settings, and the changes people make there.

import AppKit
import HelperLink
import SwiftUI

// The name is looked up once, when the row is made, since the list sorts and redraws by it.
struct AppRow: Identifiable, Equatable {
  let bundleId: String
  let name: String
  var id: String { bundleId }

  init(bundleId: String) {
    self.bundleId = bundleId
    name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
      .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleId
  }
}

func appRows(_ bundleIds: Set<String>) -> [AppRow] {
  bundleIds.map(AppRow.init).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

struct NoteRow: Equatable {
  let app: AppRow
  let note: AppNote
}

// The grants of other apps, read less often than the rest: each costs a call to tccd or to another app's files.
private struct GrantReading {
  let relevant: [AppGrant]
  let states: [String: GrantState]

  init() {
    relevant = installedAppGrants()
    states = Dictionary(uniqueKeysWithValues: relevant.map { ($0.id, grantState($0)) })
  }
}

// What the window reads each second, off the main thread.
private struct Reading {
  let accessibility: Bool
  let accessibilityIsLimited: Bool
  let permissions: [SystemPermission: PermissionState]
  let excluded: [AppRow]
  let recent: [ActivityRecord]
  let appNames: [String: String]
  let notes: [NoteRow]
  let login: LoginState
  let showsMenuBarItem: Bool
  let usesScreenWhenAway: Bool
  let worksInWindowsWhileLocked: Bool
  let needsConfirmation: Bool
  let use: AgentUse?
  let clients: [String]
  let grants: GrantReading?

  init(withGrants: Bool) {
    accessibility = AXIsProcessTrusted()
    accessibilityIsLimited = accessibilityIsForChosenApps
    permissions = Dictionary(uniqueKeysWithValues: SystemPermission.allCases.map { ($0, permissionState($0)) })
    var rows: [String: AppRow] = [:]
    func appRow(_ bundleId: String) -> AppRow {
      if let row = rows[bundleId] { return row }
      let row = AppRow(bundleId: bundleId)
      rows[bundleId] = row
      return row
    }
    excluded = Preferences.excludedApps.map(appRow).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    recent = recentActivity(limit: 50)
    appNames = Dictionary(uniqueKeysWithValues: Set(recent.map(\.bundleId)).map { ($0, appRow($0).name) })
    notes = AppNotes.all.flatMap { bundleId, notes in
      let app = appRow(bundleId)
      return notes.map { NoteRow(app: app, note: $0) }
    }.sorted { $0.note.time > $1.note.time }
    login = LaunchAtLogin.state
    showsMenuBarItem = Preferences.showsMenuBarItem
    usesScreenWhenAway = Preferences.usesScreenWhenAway
    worksInWindowsWhileLocked = Preferences.worksInWindowsWhileLocked
    needsConfirmation = !OpenAccess.isConfirmed(in: Configuration.directories)
    use = LiveActivity.current
    clients = connectedClients()
    grants = withGrants ? GrantReading() : nil
  }
}

let accessibilityId = "accessibility"

@MainActor final class ControlModel: ObservableObject {
  @Published var accessibility = false
  // The user lets Backstage control chosen apps only (macOS 27.3).
  @Published var accessibilityIsLimited = false
  // What macOS answers this process, which is what agents get.
  @Published var permissions: [SystemPermission: PermissionState] = [:]
  @Published var permissionRequests: [PermissionRequest] = []
  // Permissions and grants the user was sent to System Settings for, which their rows explain until they are on.
  @Published var inSettings: Set<String> = []
  // Permissions whose macOS prompt is up.
  @Published var prompting: Set<SystemPermission> = []
  private var lastSettingsCheck = Date.distantPast
  private var checkingSettings = false
  @Published var excluded: [AppRow] = []
  @Published var recent: [ActivityRecord] = []
  // The names of the apps in recent, by bundle id.
  @Published var appNames: [String: String] = [:]
  @Published var grants: [String: GrantState] = [:]
  // The grants of installed apps with ready operations.
  @Published var relevantGrants: [AppGrant] = []
  @Published var asking: Set<String> = []
  @Published var problem: String?
  @Published var login = LoginState.unavailable
  @Published var loginProblem: String?
  @Published var showsMenuBarItem = false
  @Published var usesScreenWhenAway = false
  @Published var worksInWindowsWhileLocked = false
  @Published var needsConfirmation = false
  @Published var notes: [NoteRow] = []
  @Published var headline = Headline(accessibility: true, needsConfirmation: false, use: nil, clients: [])
  private let live: Bool
  private var timer: Timer?
  private let reader = DispatchQueue(label: "control-model.read", qos: .userInitiated)
  // One read at a time; a refresh asked for meanwhile reads again when it ends, so it sees the latest change.
  private var reading = false
  private var readAgain = false
  private var lastGrants = Date.distantPast
  private static let grantSeconds = 5.0

  // A live model refreshes every second; a fixed one, for rendering a state, does not read anything. The first
  // read is made at once, so the window opens with its content.
  init(live: Bool = true) {
    self.live = live
    guard live else { return }
    apply(Reading(withGrants: false))
    // A timer scheduled from the main thread fires on the main run loop.
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
  }

  isolated deinit { timer?.invalidate() }

  // Called on the main thread; reads in the background and publishes there.
  func refresh() {
    guard live else { return }
    guard !reading else {
      readAgain = true
      return
    }
    reading = true
    let withGrants = Date().timeIntervalSince(lastGrants) >= Self.grantSeconds
    if withGrants { lastGrants = Date() }
    reader.async {
      let reading = Reading(withGrants: withGrants)
      DispatchQueue.main.async {
        self.apply(reading)
        self.reading = false
        if self.readAgain {
          self.readAgain = false
          self.refresh()
        }
      }
    }
  }

  private func apply(_ reading: Reading) {
    let trusted = reading.accessibility
    if trusted != accessibility { accessibility = trusted }
    if reading.accessibilityIsLimited != accessibilityIsLimited { accessibilityIsLimited = reading.accessibilityIsLimited }
    let current = reading.permissions
    if current != permissions { permissions = current }
    for (permission, state) in current where state == .granted { PermissionRequests.remove(permission) }
    let asked = PermissionRequests.all
    if asked != permissionRequests { permissionRequests = asked }
    if let read = reading.grants {
      if read.states != grants { grants = read.states }
      if read.relevant.map(\.id) != relevantGrants.map(\.id) || read.relevant.map(\.name) != relevantGrants.map(\.name) { relevantGrants = read.relevant }
    }
    let done = inSettings.filter { id in
      if id == accessibilityId { return trusted && !reading.accessibilityIsLimited }
      if let permission = SystemPermission(rawValue: id) { return current[permission] == .granted }
      return grants[id] == .granted
    }
    if !done.isEmpty { inSettings.subtract(done) }
    checkSettingsIfWaiting()
    if reading.excluded != excluded { excluded = reading.excluded }
    if reading.recent != recent { recent = reading.recent }
    if reading.appNames != appNames { appNames = reading.appNames }
    if reading.notes != notes { notes = reading.notes }
    if reading.login != login { login = reading.login }
    if reading.showsMenuBarItem != showsMenuBarItem { showsMenuBarItem = reading.showsMenuBarItem }
    if reading.usesScreenWhenAway != usesScreenWhenAway { usesScreenWhenAway = reading.usesScreenWhenAway }
    if reading.worksInWindowsWhileLocked != worksInWindowsWhileLocked { worksInWindowsWhileLocked = reading.worksInWindowsWhileLocked }
    if reading.needsConfirmation != needsConfirmation { needsConfirmation = reading.needsConfirmation }
    let now = Headline(accessibility: trusted, needsConfirmation: reading.needsConfirmation, use: reading.use, clients: reading.clients)
    if now != headline { headline = now }
  }

  // macOS asks one prompt at a time and waits for the answer, so the requests run in turn, off the main thread.
  func request(_ chosen: [AppGrant]) {
    let pending = chosen.filter { !asking.contains($0.id) }
    asking.formUnion(pending.map(\.id))
    DispatchQueue.global().async {
      for grant in pending {
        requestGrant(grant)
        DispatchQueue.main.async {
          self.asking.remove(grant.id)
          self.lastGrants = .distantPast
          self.refresh()
        }
      }
    }
  }

  func state(of permission: SystemPermission) -> PermissionState { permissions[permission] ?? .unknown }

  // The button for a permission that is off says where it leads: macOS's prompt, or System Settings once the user is
  // there or macOS has answered no, where `allow` leads too.
  func allowLabel(for permission: SystemPermission) -> String {
    inSettings.contains(permission.rawValue) || state(of: permission) == .denied ? ControlTexts.openSettings : ControlTexts.allow
  }

  // The user chose Allow for one of Backstage's own permissions: macOS's prompt, or its pane in System Settings.
  // When the prompt ends without the grant, or macOS shows none, the row says what to turn on in System Settings
  // and offers to open it, so Allow never leaves the user without a next step. The answer is still watched.
  func allow(_ permission: SystemPermission) {
    prompting.insert(permission)
    askForPermission(permission) { [weak self] granted in
      guard let self else { return }
      self.prompting.remove(permission)
      if !granted { self.inSettings.insert(permission.rawValue) }
      self.refresh()
    }
  }

  func openSettings(for permission: SystemPermission) {
    openPrivacyPane(permission.pane)
    inSettings.insert(permission.rawValue)
  }

  func notNow(_ request: PermissionRequest) {
    PermissionRequests.remove(request.permission)
    refresh()
  }

  func allowAccessibility() {
    guard !isTrustedAskingForAccessibility() else { return }
    openPrivacyPane("Privacy_Accessibility")
    inSettings.insert(accessibilityId)
  }

  // A grant macOS has already answered changes only in System Settings.
  func allowInSettings(_ grant: AppGrant) {
    openPrivacyPane(grant.pane)
    inSettings.insert(grant.id)
  }

  // A permission turned on in System Settings reaches this process only after a restart, so while the user is there
  // a new process reads the answer every few seconds, and the app restarts once it is on.
  private func checkSettingsIfWaiting() {
    let waiting = SystemPermission.allCases.filter { inSettings.contains($0.rawValue) && permissions[$0] != .granted }
    guard !waiting.isEmpty, !checkingSettings, Date().timeIntervalSince(lastSettingsCheck) >= 2 else { return }
    checkingSettings = true
    lastSettingsCheck = Date()
    DispatchQueue.global().async {
      let now = permissionStatesNow()
      DispatchQueue.main.async {
        self.checkingSettings = false
        if waiting.contains(where: { now?[$0] == .granted }) { restartWhenIdleForNewGrant() }
      }
    }
  }

  func exclude(_ url: URL) {
    guard let bundleId = Bundle(url: url)?.bundleIdentifier else {
      problem = ControlTexts.cannotExclude
      return
    }
    Preferences.excludedApps.insert(bundleId)
    writeActivity(client: settingsClient, bundleId: bundleId, event: "excluded")
    problem = Preferences.excludedApps.contains(bundleId) ? nil : ControlTexts.saveFailed
    refresh()
  }

  func include(_ row: AppRow) {
    Preferences.excludedApps.remove(row.bundleId)
    writeActivity(client: settingsClient, bundleId: row.bundleId, event: "included")
    refresh()
  }

  func confirmEveryApp() {
    Preferences.confirmEveryApp()
    writeActivity(client: settingsClient, bundleId: "*", event: "every_app_confirmed")
    refresh()
  }

  func remove(_ entry: NoteRow) {
    do {
      try AppNotes.remove(entry.note.id, from: entry.app.bundleId)
      problem = nil
    } catch {
      problem = ControlTexts.saveFailed
    }
    refresh()
  }

  func setScreenWhenAway(_ on: Bool) {
    Preferences.usesScreenWhenAway = on
    writeActivity(client: settingsClient, bundleId: "*", event: on ? "away_on" : "away_off")
    refresh()
  }

  func setWindowsWhileLocked(_ on: Bool) {
    Preferences.worksInWindowsWhileLocked = on
    writeActivity(client: settingsClient, bundleId: "*", event: on ? "locked_windows_on" : "locked_windows_off")
    refresh()
  }

  func setLogin(_ on: Bool) {
    do {
      try LaunchAtLogin.set(on)
      loginProblem = nil
    } catch {
      loginProblem = ControlTexts.loginFailed(error.localizedDescription)
    }
    refresh()
  }

  func setMenuBarItem(_ on: Bool) {
    Preferences.showsMenuBarItem = on
    MenuBarItem.shared.update()
    refresh()
  }
}
