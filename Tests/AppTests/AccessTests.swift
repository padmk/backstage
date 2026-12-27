// Which apps agents may use, called as the helper calls it: apps that are never available, the user's exclusions, the one
// question after an update from a version with an app list, and the activity log's bounds. Files go to a temporary home.

import Foundation
import HelperLink
import Synchronization
import Testing

@testable import App

@Suite struct ClientNameTests {
  @Test func keepsAnOrdinaryName() {
    #expect(sessionClientName("claude-code") == "claude-code")
  }

  @Test func keepsOneShortLine() throws {
    let name = try #require(sessionClientName("agent\n\u{1b}[31m" + String(repeating: "x", count: 100_000)))
    #expect(name.count <= 40)
    #expect(!name.contains("\n") && !name.contains("\u{1b}"))
  }

  @Test(arguments: ["settings", "Settings", "you", "You"])
  func cannotPassForTheUser(name: String) {
    #expect(sessionClientName(name) == nil)
  }

  @Test func takesNothingThatIsNotAName() {
    #expect(sessionClientName(nil) == nil)
    #expect(sessionClientName(42) == nil)
    #expect(sessionClientName("") == nil)
    #expect(sessionClientName("\n\t") == nil)
  }
}

private let neverAvailable = [
    "com.apple.Passwords", "com.apple.Passwords.MenuBarExtra", "com.apple.keychainaccess", "com.apple.SecurityAgent",
    "com.apple.loginwindow", "com.apple.tcc.AuthorizationPromptService", "Electrum",
    "com.apple.AuthKitUI.AKAuthorizationRemoteViewService", "com.apple.authkit.AuthKitHeadlessUIHelper", "com.apple.AMSUIAuthenticationViewService",
    "com.apple.appkit.xpc.TrustedUIService", "com.apple.AMSUIPaymentViewService", "com.apple.PassKit.PaymentAuthorizationUIExtension",
    "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
    "org.keepassx.keepassxc", "com.hicknhacksoftware.MacPass", "me.proton.pass.electron", "in.sinew.Enpass-Desktop",
    "com.lastpass.LastPass", "com.lastpass.lastpassmacdesktop", "com.keepersecurity.passwordmanager", "com.nordsec.nordpass",
    "com.SiberSystems.RoboForm", "com.sibersystems.RoboFormMac", "app.elpass.macos", "com.safeincloud.Safe-In-Cloud.OSX",
    "pw.buttercup.desktop", "net.antelle.keeweb", "com.jumpcloud.pwm.desktop.live", "com.yubico.yubioath", "io.ente.auth.mac",
    "com.ledger.live", "com.sparrowwallet.sparrow", "io.trezor.TrezorSuite", "ch.shiftcrypto.BitBoxApp", "io.atomicwallet",
    "zksnacks.wasabiwallet", "io.bluewallet.bluewallet", "org.bitcoin.Bitcoin-Qt", "COM.LASTPASS.LASTPASS",
]

@Suite struct NeverAvailableTests {
  @Test(arguments: neverAvailable)
  func keepsSecrets(bundleId: String) {
    #expect(isNeverAvailable(bundleId))
  }

  @Test(arguments: ["com.apple.finder", "com.apple.Notes", "com.nordsec.nordvpn", "com.example.passwordsapp"])
  func otherAppsStayAvailable(bundleId: String) {
    #expect(!isNeverAvailable(bundleId))
  }
}

// These change the app's directories, which the whole process shares, so they run one at a time.
@Suite struct GrantTests {
  // An app that turns this process away is neither one without windows nor a missing grant.
  @Test func beingTurnedAwayIsNotAMissingWindow() throws {
    try requireNotTurnedAway(.absent, isTrusted: true)
    try requireNotTurnedAway(.unreadable(.cannotComplete), isTrusted: true)
    for (isTrusted, advice) in [(true, "open it again"), (false, "allow it under Settings")] {
      let error = #expect(throws: HelperError.self) { try requireNotTurnedAway(.unreadable(.apiDisabled), isTrusted: isTrusted) }
      #expect(error?.code == "permission_missing" && error?.message.contains(advice) == true)
    }
  }

  @Test func aGrantForChosenAppsCoversOnlyThem() {
    let chosen = { (query: [String: String]) in query["target"] == "com.example.chosen" }
    #expect(accessibilityCovers("com.example.chosen", isTrusted: true, targetOption: "target", check: chosen))
    #expect(!accessibilityCovers("com.example.other", isTrusted: true, targetOption: "target", check: chosen))
    // An app without a bundle id cannot be chosen.
    #expect(!accessibilityCovers("", isTrusted: true, targetOption: "target", check: chosen))
    #expect(accessibilityCovers("", isTrusted: true, targetOption: "target") { $0["target"] == "*" })
  }

  @Test func beforeSuchGrantsOneCoversEveryAppAndNoneCoversNothing() {
    #expect(accessibilityCovers("com.example.other", isTrusted: true, targetOption: nil) { _ in false })
    #expect(!accessibilityCovers("com.example.other", isTrusted: false, targetOption: "target") { _ in true })
  }

  @Test func theListOfAppsMarksWhatTheGrantLeavesOut() {
    #expect(AccessibilityReach.chosenApps.mark(.allowed, covers: false) == "not_granted")
    #expect(AccessibilityReach.chosenApps.mark(.allowed, covers: true) == nil)
    #expect(AccessibilityReach.chosenApps.mark(.excluded, covers: false) == "excluded")
    // Said once for all apps.
    #expect(AccessibilityReach.missing.mark(.allowed, covers: false) == nil)
    #expect(AccessibilityReach.everyApp.mark(.allowed, covers: false) == nil)
  }

  @Test func theScreenIsFreeOnlyWithTheSettingAnUnlockedScreenAndNobodyThere() {
    #expect(screenIsFree(isAllowed: true, isLocked: false, idleSeconds: awaySeconds))
    #expect(!screenIsFree(isAllowed: true, isLocked: false, idleSeconds: awaySeconds - 1))
    #expect(!screenIsFree(isAllowed: false, isLocked: false, idleSeconds: 3600))
    #expect(!screenIsFree(isAllowed: true, isLocked: true, idleSeconds: 3600))
  }
}

@Suite(.serialized) struct AccessFileTests {
  private func app(_ bundleId: String) -> AppIdentity {
    AppIdentity(pid: 0, bundleId: bundleId, name: bundleId, processStart: nil, path: nil)
  }

  private func write(_ text: String, to path: String) throws { try text.write(toFile: path, atomically: true, encoding: .utf8) }

  @Test func aNewUserStartsWithEveryAppExceptThoseThatKeepSecrets() throws {
    try withTemporaryHome {
      #expect(AccessGate.access(app("com.example.other")) == .allowed)
      for bundleId in neverAvailable { #expect(AccessGate.access(app(bundleId)) == .neverAvailable, "\(bundleId)") }
      #expect(AccessGate.access(app("")) == .neverAvailable)
    }
  }

  @Test func anExcludedAppStaysOutWhateverTheCaseOfItsIdentifier() throws {
    try withTemporaryHome {
      Preferences.excludedApps = ["com.example.Private"]
      #expect(AccessGate.access(app("com.example.private")) == .excluded)
      #expect(!installedAppGrants().isEmpty)
      Preferences.excludedApps = ["com.apple.finder"]
      #expect(!installedAppGrants().contains { $0.id == "finder" })
    }
  }

  // Someone who kept a list agrees to the change once; until then the list still decides.
  @Test func anEarlierListDecidesUntilTheUserConfirms() throws {
    try withTemporaryHome {
      let directories = Configuration.directories
      try write(#"{"approvals":[{"bundle_id":"com.example.listed","signer":"team:A"}]}"#, to: directories.approvalsPath)
      try write(#"{"allowedComputers":["studio"]}"#, to: directories.settingsPath)
      #expect(AccessGate.access(app("com.example.listed")) == .allowed)
      #expect(AccessGate.access(app("com.example.other")) == .unconfirmed)
      #expect(OpenAccess.earlierComputers(in: directories) == ["studio"])
      Preferences.confirmEveryApp()
      #expect(AccessGate.access(app("com.example.other")) == .allowed)
    }
  }

  // The other Macs and a locked screen are new to them, so they are asked too, and lose nothing meanwhile.
  @Test func whoeverAllowedEveryAppBeforeKeepsItUntilTheyConfirm() throws {
    try withTemporaryHome {
      let directories = Configuration.directories
      try write(#"{"allowsEveryApp":true,"allowedComputers":["studio"]}"#, to: directories.settingsPath)
      #expect(AccessGate.access(app("com.example.other")) == .allowed)
      #expect(!OpenAccess.isConfirmed(in: directories))
      #expect(!Preferences.worksInWindowsWhileLocked)
      #expect(OpenAccess.refusal(of: "studio", in: directories) == nil)
      #expect(OpenAccess.refusal(of: "Studio", in: directories) != nil)
    }
  }

  @Test func anApprovalThatRanOutAllowsNothing() throws {
    try withTemporaryHome {
      try write(#"{"approvals":["broken",{"bundle_id":"com.example.old","expires_at":"2026-01-01T00:00:00Z"},{"bundle_id":"com.example.odd","expires_at":5},{"bundle_id":"com.example.new","expires_at":"2099-01-01T00:00:00Z"}]}"#,
                to: Configuration.directories.approvalsPath)
      #expect(OpenAccess.earlierApps(in: Configuration.directories) == ["com.example.new"])
    }
  }

  // Without the list of excluded apps, any app may be on it.
  @Test(arguments: [#"{"everyAppConfirmed":true,"excludedApps":["com.example.private"],"#,
                    #"{"everyAppConfirmed":true,"excludedApps":"com.example.private"}"#,
                    #"{"everyAppConfirmed":true,"excludedApps":["com.example.private",5]}"#])
  func exclusionsThatCannotBeReadAllowNothing(settings: String) throws {
    try withTemporaryHome {
      try write(settings, to: Configuration.directories.settingsPath)
      // An earlier list does not decide either.
      try write(#"{"approvals":[{"bundle_id":"com.example.private"}]}"#, to: Configuration.directories.approvalsPath)
      #expect(AccessGate.access(app("com.example.private")) == .unknown)
      #expect { try AccessGate.require(app("com.example.other"), session: AgentSession()) } throws: { ($0 as? HelperError)?.code == "not_allowed" }
    }
  }

  // The settings can turn unreadable at any moment, also between two looks at them.
  @Test func anExcludedAppStaysOutWhileTheSettingsChange() throws {
    try withTemporaryHome {
      let path = Configuration.directories.settingsPath
      try write(#"{"everyAppConfirmed":true,"excludedApps":["com.example.private"]}"#, to: path)
      let (readable, broken) = (path + ".readable", path + ".broken")
      try write(#"{"everyAppConfirmed":true,"excludedApps":["com.example.private"]}"#, to: readable)
      try write("{", to: broken)
      let isOver = Mutex(false), ended = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        while !isOver.withLock({ $0 }) {
          for file in [broken, readable] {
            unlink(path + ".next")
            link(file, path + ".next")
            rename(path + ".next", path)
          }
        }
        ended.signal()
      }
      defer {
        isOver.withLock { $0 = true }
        ended.wait()
      }
      let answers = Set((0..<3000).map { _ in AccessGate.access(app("com.example.private")) })
      #expect(answers.isSubset(of: [.excluded, .unknown]), "\(answers)")
    }
  }

  // Alternating between two valid files that each refuse the app (unconfirmed without exclusions vs confirmed with
  // exclusion) must never combine exclusions from one with confirmation from the other to allow the app.
  @Test func alternatingValidRefusingSettingsNeverAllowAnApp() throws {
    try withTemporaryHome {
      let path = Configuration.directories.settingsPath
      let (unconfirmed, excluded) = (path + ".unconfirmed", path + ".excluded")
      try write(#"{"everyAppConfirmed":false,"excludedApps":[]}"#, to: unconfirmed)
      try write(#"{"everyAppConfirmed":true,"excludedApps":["com.example.private"]}"#, to: excluded)
      try write(#"{"everyAppConfirmed":true,"excludedApps":["com.example.private"]}"#, to: path)
      let isOver = Mutex(false), ended = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        while !isOver.withLock({ $0 }) {
          for file in [unconfirmed, excluded] {
            unlink(path + ".next")
            link(file, path + ".next")
            rename(path + ".next", path)
          }
        }
        ended.signal()
      }
      defer {
        isOver.withLock { $0 = true }
        ended.wait()
      }
      let answers = Set((0..<3000).map { _ in AccessGate.access(app("com.example.private")) })
      #expect(answers.isSubset(of: [.excluded, .unconfirmed, .unknown]), "\(answers)")
      #expect(!answers.contains(.allowed), "Combined two refusing settings files into .allowed: \(answers)")
    }
  }

  @Test func anAppExcludedDuringTheWaitForTheUserStaysOut() throws {
    try withTemporaryHome {
      let target = app("com.example.other")
      var looks = 0
      #expect {
        try waitForUser(in: target, connection: Connection(descriptor: -1)) { _ in
          looks += 1
          guard looks == 1 else { return }
          Preferences.confirmEveryApp()
          Preferences.excludedApps = [target.bundleId]
          throw HelperError(code: "user_active", message: "")
        }
      } throws: { ($0 as? HelperError)?.code == "not_allowed" }
      #expect(looks == 2)
    }
  }

  // The switch of 0.6 was off by default, so on is what the user chose.
  @Test func workOnALockedScreenSwitchedOnBeforeStaysOn() throws {
    try withTemporaryHome {
      try write(#"{"worksInWindowsWhileLocked":true}"#, to: Configuration.directories.settingsPath)
      #expect(!OpenAccess.isConfirmed(in: Configuration.directories))
      #expect(Preferences.worksInWindowsWhileLocked)
    }
  }

  @Test func settingsThatCannotBeReadAreKeptBesideTheNewOnes() throws {
    try withTemporaryHome {
      let path = Configuration.directories.settingsPath
      try write(#"{"excludedApps":["com.example.private"],"#, to: path)
      Preferences.showsMenuBarItem = false
      #expect(try String(contentsOfFile: path + ".unreadable", encoding: .utf8).contains("com.example.private"))
      Preferences.showsMenuBarItem = true
      #expect(try String(contentsOfFile: path + ".unreadable", encoding: .utf8).contains("com.example.private"))
    }
  }

  // A picture tells no button from a heading, and an argument that is off is as good as none.
  @Test func aRoleNeedsElementsAndAnUnsetPlaceDoesNot() throws {
    try withTemporaryHome {
      #expect(worksOnLockedWindows("press", params: ["name": "Save"]))
      #expect(!worksOnLockedWindows("press", params: ["name": "Save", "role": "Button"]))
      #expect(!worksOnLockedWindows("press", params: ["name": "Save", "action": "Delete"]))
      #expect(!worksOnLockedWindows("type_text", params: ["text": "a", "window": "Draft"]))
      #expect(worksOnLockedWindows("get_window_state", params: ["menu_bar": false, "menu_extras": false]))
      #expect(worksOnLockedWindows("press", params: ["name": "Save"]))
      #expect(!worksOnLockedWindows("press", params: ["name": "Clock", "foreground": true]))
      #expect(!worksOnLockedWindows("get_window_state", params: ["menu_bar": true]))
    }
  }

  @Test func damagedFilesFromBeforeAllowNothing() throws {
    try withTemporaryHome {
      try write("{not json", to: Configuration.directories.approvalsPath)
      #expect(AccessGate.access(app("com.example.other")) == .unconfirmed)
    }
  }

  @Test func notesKeepTheLatestFewLines() throws {
    try withTemporaryHome {
      for number in 1...10 { try AppNotes.add("Tip \(number)\nwith a second line", to: "com.example.app", client: "agent") }
      try AppNotes.add("Tip 9 with a second line", to: "com.example.app", client: "agent")
      let notes = AppNotes.of("com.example.app")
      #expect(notes.count == AppNotes.maxPerApp)
      #expect(notes.last?.text == "Tip 9 with a second line")
      #expect(Set(notes.map(\.text)).count == notes.count)
      try AppNotes.remove(try #require(notes.first).id, from: "com.example.app")
      #expect(AppNotes.of("com.example.app").count == AppNotes.maxPerApp - 1)
      #expect(throws: HelperError.self) { try AppNotes.add(String(repeating: "x", count: 301), to: "com.example.app", client: nil) }
      #expect(throws: HelperError.self) { try AppNotes.add(" \n", to: "com.example.app", client: nil) }
      // Notes that cannot be read are never written over.
      let path = Configuration.directories.config + "/app-notes.json"
      try Data("{".utf8).write(to: URL(fileURLWithPath: path))
      helperError("store_failed") { try AppNotes.add("New", to: "com.example.app", client: nil) }
      #expect(FileManager.default.contents(atPath: path) == Data("{".utf8))
      #expect(AppNotes.all.isEmpty)
    }
  }

  @Test func staysBoundedInBytesWhateverTheRecords() throws {
    try withTemporaryHome {
      let long = String(repeating: "a", count: 3000)
      for _ in 0..<1500 { writeActivity(client: "agent", bundleId: long, event: "used") }
      let size = try #require(try FileManager.default.attributesOfItem(atPath: Configuration.directories.decisionLogPath)[.size] as? Int)
      #expect(size <= activityLogLimit + 4096)
      #expect(recentActivity(limit: 50).count == 50)
    }
  }

  @Test func skipsAnOversizedOrBrokenLineAndShowsTheRest() throws {
    try withTemporaryHome {
      let path = Configuration.directories.decisionLogPath
      func append(_ data: Data) throws {
        let handle = try #require(FileHandle(forWritingAtPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.close()
      }
      func oversized(_ count: Int) -> Data {
        Data(("{\"app\":\"" + String(repeating: "x", count: count) + "\",\"decision\":\"used\"}\n").utf8)
      }
      writeActivity(client: "agent", bundleId: "com.example.first", event: "used")
      try append(oversized(100_000) + Data([0xff, 0xfe, 0x0a]) + Data("{not json\n".utf8))
      writeActivity(client: "agent", bundleId: "com.example.last", event: "added")
      #expect(recentActivity(limit: 50).map(\.bundleId) == ["com.example.last", "com.example.first"])

      // Past the limit, the next write cuts the log back without the oversized line.
      try append(oversized(1_000_000))
      writeActivity(client: "agent", bundleId: "com.example.next", event: "added")
      let size = try #require(try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int)
      #expect(size < 4096)
      #expect(recentActivity(limit: 50).map(\.bundleId) == ["com.example.next", "com.example.last", "com.example.first"])
      #expect(recentActivity(limit: 50).allSatisfy { $0.time != nil })

      // Historical ISO-8601 timestamps with Z and numeric offsets both parse.
      try append(Data("{\"time\":\"2026-12-20T10:11:12Z\",\"app\":\"com.example.utc\",\"decision\":\"used\"}\n".utf8))
      try append(Data("{\"time\":\"2026-12-20T11:11:12+01:00\",\"app\":\"com.example.offset\",\"decision\":\"used\"}\n".utf8))
      let parsed = recentActivity(limit: 2)
      #expect(parsed.count == 2)
      #expect(parsed[0].time != nil && parsed[0].time == parsed[1].time)
    }
  }
}

// The user's exclusions and agreement change only in the window, so no path an operation takes may reach their files.
@Suite struct OwnFileTests {
  private func settings(in folder: TemporaryFolder) throws -> Directories {
    try folder.file("Home/.config/backstage/settings.json")
    try folder.file("Home/.config/other/settings.json")
    return Directories(home: folder.path + "/Home")
  }

  @Test func ownFilesAreRefusedUnderEveryName() throws {
    let folder = try TemporaryFolder()
    let directories = try settings(in: folder)
    let home = folder.path + "/Home"
    try folder.link("ToConfig", to: home + "/.config")
    for path in [home + "/.config/backstage/settings.json", home + "/.config/backstage", folder.path + "/ToConfig/backstage",
                 home + "/.CONFIG/Backstage/settings.json", home + "/.config/backstage/new.pdf", "/System/Volumes/Data/private" + home + "/.config/backstage"] {
      helperError("not_allowed") { try requireNotOwnFile(path, directories: directories) }
    }
    // Folders around them open like any other, but cannot go to the Trash.
    for path in [home, home + "/.config", "/"] {
      try requireNotOwnFile(path, directories: directories)
      helperError("not_allowed") { try requireNotOwnFile(path, orAround: true, directories: directories) }
    }
    for path in [home + "/.config/other", home + "/.config/other/settings.json", folder.path + "/ToConfig", home + "/missing"] {
      try requireNotOwnFile(path, orAround: true, directories: directories)
    }
  }

  @Test func aLinkToTheirFolderCannotBeTrashedEither() throws {
    let folder = try TemporaryFolder()
    try folder.file("dotfiles/backstage/settings.json")
    try folder.folder("Home")
    try folder.link("Home/.config", to: folder.path + "/dotfiles")
    let directories = Directories(home: folder.path + "/Home")
    for path in ["/Home/.config", "/dotfiles", "/dotfiles/backstage"] {
      helperError("not_allowed") { try requireNotOwnFile(folder.path + path, orAround: true, directories: directories) }
    }
  }

  @Test func trashRefusesThemBeforeAnythingMoves() throws {
    let folder = try TemporaryFolder()
    let directories = try settings(in: folder)
    let trash = try #require(knowledge(matching: "com.apple.finder")?.operations.first { $0.name == "trash" })
    Configuration.$testDirectories.withValue(directories) {
      _ = helperError("not_allowed") { try trash.run(["path": directories.config]) }
    }
    helperError("not_allowed") { try trash.run(["path": "~"]) }
    #expect(FileManager.default.fileExists(atPath: directories.settingsPath))
  }

  @Test func launchAppStartsNothingThroughAnotherApp() throws {
    let folder = try TemporaryFolder()
    let directories = try settings(in: folder)
    for (name, id) in [("Vault", "com.1password.1password"), ("Editor", "com.example.editor")] {
      try folder.file("\(name).app/Contents/Info.plist", contents: "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(id)</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>")
    }
    let document = try folder.file("notes.kdbx")
    let finder = AppIdentity(pid: 0, bundleId: "com.apple.finder", name: "Finder", processStart: nil, path: nil)
    let editor = AppIdentity(pid: 0, bundleId: "com.example.editor", name: "Editor", processStart: nil, path: nil)
    func open(_ path: String, in app: AppIdentity) throws {
      try requireOpenable(URL(fileURLWithPath: path), in: app, session: AgentSession())
    }
    try Configuration.$testDirectories.withValue(directories) {
      try Data("{\"everyAppConfirmed\": true}".utf8).write(to: URL(fileURLWithPath: directories.settingsPath))
      for app in [finder, editor] { helperError("not_allowed") { try open(folder.path + "/Vault.app", in: app) } }
      helperError("not_allowed") { try open(directories.settingsPath, in: editor) }
      helperError("invalid_arguments") { try open(folder.path + "/Editor.app", in: finder) }
      helperError("invalid_arguments") { try open(document, in: finder) }
      try open(folder.path + "/Home/.config/other", in: finder)
      try open(folder.path + "/Home", in: finder)
      try open(document, in: editor)
    }
  }
}

private func withTemporaryHome(_ body: () throws -> Void) throws {
  let path = FileManager.default.temporaryDirectory.appendingPathComponent("list-tests-" + UUID().uuidString).path
  try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  // A temporary folder left behind only takes space.
  defer { try? FileManager.default.removeItem(atPath: path) }
  try Configuration.$testDirectories.withValue(Directories(testHome: path)) { try body() }
}
