// The Settings tab, from what most people set to what few do: how Backstage runs, what macOS has granted, commands, what
// agents may do when nobody is at the Mac, the apps kept out, the apps whose data agents reach directly, and their notes.

import AppKit
import HelperLink
import SwiftUI

private struct Allowed: View {
  var body: some View {
    Label(ControlTexts.allowed, systemImage: "checkmark.circle.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.success)
  }
}

private struct ChoiceSwitch: View {
  let title: String
  let isOn: Bool
  let set: (Bool) -> Void

  var body: some View {
    Toggle(title, isOn: Binding(get: { isOn }, set: { set($0) })).labelsHidden().toggleStyle(.switch).tint(Palette.sky)
  }
}

// One of Backstage's own optional permissions; once the user is in System Settings for it, the row says what to turn
// on there.
private struct PermissionRow: View {
  let permission: SystemPermission
  @ObservedObject var model: ControlModel

  var body: some View {
    let opened = model.inSettings.contains(permission.rawValue)
    ControlRow(icon: .symbol(permissionSymbol(permission)), title: permission.name,
               detail: opened ? ControlTexts.turnOnInSettings : permission.purpose,
               detailColor: opened ? Palette.sky : Palette.secondary) {
      if model.state(of: permission) == .granted {
        Allowed()
      } else if model.prompting.contains(permission) {
        Text(ControlTexts.waitingForMacOS).font(.system(size: 13)).foregroundStyle(Palette.secondary)
      } else {
        Button(model.allowLabel(for: permission)) {
          if opened { model.openSettings(for: permission) } else { model.allow(permission) }
        }.buttonStyle(ChoiceStyle(kind: .plain, compact: true))
      }
    }
  }
}

// Asking macOS is the only thing this row can do: once macOS has an answer, only System Settings changes it. macOS shows
// no prompt for another app's data, so such a row leads to Full Disk Access, with a panel to drag Backstage from.
private struct GrantRow: View {
  let grant: AppGrant
  @ObservedObject var model: ControlModel

  var body: some View {
    let state = model.grants[grant.id] ?? .unknown
    let isAppData = if case .appData = grant.kind { true } else { false }
    let opened = model.inSettings.contains(grant.id) && !isAppData
    let detail = opened ? ControlTexts.turnOnInSettings
      : isAppData ? "\(grant.purpose). \(ControlTexts.needsFullDiskAccess)"
      : state == .unknown ? "\(grant.purpose). \(ControlTexts.unknownUntilOpen)" : grant.purpose
    ControlRow(icon: .app(grant.appBundleId), title: grant.name, detail: detail, detailColor: opened ? Palette.sky : Palette.secondary) {
      if isAppData {
        Button(ControlTexts.addInSettings) {
          model.request([grant])
          showDragIntoSettings(for: grant)
        }.buttonStyle(ChoiceStyle(kind: .plain, compact: true))
      } else if model.asking.contains(grant.id) {
        Text(ControlTexts.asking).font(.system(size: 13)).foregroundStyle(Palette.secondary)
      } else if state == .denied {
        Button(ControlTexts.openSettings) { model.allowInSettings(grant) }.buttonStyle(ChoiceStyle(kind: .plain, compact: true))
      } else {
        Button(ControlTexts.allow) { model.request([grant]) }.buttonStyle(ChoiceStyle(kind: .plain, compact: true))
      }
    }
  }
}

struct SettingsTab: View {
  @ObservedObject var model: ControlModel

  private var loginDetail: (String, Color) {
    if let problem = model.loginProblem { return (problem, Palette.coral) }
    switch model.login {
    case .needsApproval: return (ControlTexts.loginNeedsApproval, Palette.amber)
    case .unavailable: return (ControlTexts.loginUnavailable, Palette.secondary)
    case .on, .off: return (ControlTexts.openAtLoginDetail, Palette.secondary)
    }
  }

  var body: some View {
    general
    permissions
    away
    keptOut
    appData
    if !model.notes.isEmpty { notes }
    Text(ControlTexts.version(Configuration.appName, Configuration.version))
      .font(.system(size: 12)).foregroundStyle(Palette.secondary).help(Configuration.build)
      .frame(maxWidth: .infinity)
  }

  private func accessibilityDetail(opened: Bool) -> String {
    if model.accessibilityIsLimited { return opened ? ControlTexts.everyAppInSettings : ControlTexts.accessibilityForChosenApps }
    guard opened else { return ControlTexts.accessibilityPurpose }
    return Product.accessibilityIsAnOverride ? ControlTexts.overrideInSettings : ControlTexts.turnOnInSettings
  }

  private var permissions: some View {
    ListSection(heading: ControlTexts.permissions) {
      let isMissing = !model.accessibility || model.accessibilityIsLimited
      let opened = model.inSettings.contains(accessibilityId) && isMissing
      ControlRow(icon: .symbol("cursorarrow.rays"), title: ControlTexts.accessibility,
                 detail: accessibilityDetail(opened: opened),
                 detailColor: opened ? Palette.sky : Palette.secondary) {
        if !isMissing {
          Allowed()
        } else {
          Button(model.accessibility ? ControlTexts.allowEveryApp : ControlTexts.allow, action: model.allowAccessibility)
            .buttonStyle(ChoiceStyle(kind: model.accessibility ? .plain : .primary, compact: true))
        }
      }
      ForEach(SystemPermission.allCases) { permission in
        RowDivider()
        PermissionRow(permission: permission, model: model)
      }
    }
  }

  // The apps already allowed need no attention, so they share one line.
  @ViewBuilder private var appData: some View {
    let allowed = model.relevantGrants.filter { model.grants[$0.id] == .granted }
    let open = model.relevantGrants.filter { model.grants[$0.id] != .granted }
    if !model.relevantGrants.isEmpty {
      ListSection(heading: ControlTexts.appData, note: ControlTexts.appDataNote) {
        ForEach(Array(open.enumerated()), id: \.element.id) { index, grant in
          if index > 0 { RowDivider() }
          GrantRow(grant: grant, model: model)
        }
        if !allowed.isEmpty {
          if !open.isEmpty { RowDivider() }
          Label(ControlTexts.allowedApps(allowed.map(\.name)), systemImage: "checkmark.circle.fill")
            .font(.system(size: 13)).foregroundStyle(Palette.success).padding(.vertical, 12)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private var keptOut: some View {
    ListSection(heading: ControlTexts.keptOut, note: ControlTexts.keptOutNote) {
      ForEach(Array(model.excluded.enumerated()), id: \.element.id) { index, row in
        if index > 0 { RowDivider() }
        ControlRow(icon: .app(row.bundleId), title: row.name) {
          Button(ControlTexts.allowAgain) { model.include(row) }
            .accessibilityLabel("\(ControlTexts.allowAgain), \(row.name)").buttonStyle(ChoiceStyle(kind: .plain, compact: true))
        }
      }
      HStack {
        if model.excluded.isEmpty { Text(ControlTexts.nothingKeptOut).font(.system(size: 13)).foregroundStyle(Palette.secondary) }
        Spacer()
        Button(ControlTexts.exclude) { chooseApplication { model.exclude($0) } }.buttonStyle(ChoiceStyle(kind: .plain, compact: true))
      }.padding(.vertical, 10)
    }
  }

  private var away: some View {
    ListSection(heading: ControlTexts.whenAway) {
      ControlRow(icon: .symbol("cup.and.saucer"), title: ControlTexts.screenWhenAway, detail: ControlTexts.screenWhenAwayDetail) {
        ChoiceSwitch(title: ControlTexts.screenWhenAway, isOn: model.usesScreenWhenAway, set: model.setScreenWhenAway)
      }
      RowDivider()
      ControlRow(icon: .symbol("lock.display"), title: ControlTexts.windowsWhileLocked, detail: ControlTexts.windowsWhileLockedDetail) {
        ChoiceSwitch(title: ControlTexts.windowsWhileLocked, isOn: model.worksInWindowsWhileLocked, set: model.setWindowsWhileLocked)
      }
    }
  }

  private var notes: some View {
    ListSection(heading: ControlTexts.notes, note: ControlTexts.notesNote) {
      ForEach(Array(model.notes.enumerated()), id: \.element.note.id) { index, entry in
        if index > 0 { RowDivider() }
        ControlRow(icon: .app(entry.app.bundleId), title: entry.app.name, detail: entry.note.text) {
          Button(ControlTexts.remove) { model.remove(entry) }
            .accessibilityLabel("\(ControlTexts.remove), \(entry.note.text)").buttonStyle(ChoiceStyle(kind: .plain, compact: true))
        }
      }
    }
  }

  private var general: some View {
    ListSection(heading: ControlTexts.general) {
      ControlRow(icon: .symbol("sunrise"), title: ControlTexts.openAtLogin, detail: loginDetail.0, detailColor: loginDetail.1) {
        HStack(spacing: 8) {
          if model.login == .needsApproval {
            Button(ControlTexts.openLoginItems, action: LaunchAtLogin.openLoginItems).buttonStyle(ChoiceStyle(kind: .plain, compact: true))
          }
          ChoiceSwitch(title: ControlTexts.openAtLogin, isOn: model.login == .on || model.login == .needsApproval, set: model.setLogin)
            .disabled(model.login == .unavailable)
        }
      }
      RowDivider()
      ControlRow(icon: .symbol("menubar.arrow.up.rectangle"), title: ControlTexts.showInMenuBar, detail: ControlTexts.showInMenuBarDetail) {
        ChoiceSwitch(title: ControlTexts.showInMenuBar, isOn: model.showsMenuBarItem, set: model.setMenuBarItem)
          .disabled(!Preferences.isInstalledCopy)
      }
    }
  }
}

@MainActor private func chooseApplication(_ chosen: (URL) -> Void) {
  let panel = NSOpenPanel()
  panel.allowedContentTypes = [.application]
  panel.directoryURL = URL(fileURLWithPath: "/Applications")
  if panel.runModal() == .OK, let url = panel.url { chosen(url) }
}
