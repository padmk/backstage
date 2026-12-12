// The Apps tab: the switch that allows every app, and otherwise the list of apps agents may use through Backstage.
// While every app is allowed the list does not apply, so it folds away; it is kept for when the switch goes off.

import AppKit
import SwiftUI

@MainActor func chooseApplication(_ model: ControlModel) -> Bool {
  let panel = NSOpenPanel()
  panel.allowedContentTypes = [.application]
  panel.directoryURL = URL(fileURLWithPath: "/Applications")
  guard panel.runModal() == .OK, let url = panel.url else { return false }
  model.add(url)
  return true
}

extension AppRow {
  func matches(_ search: String) -> Bool {
    search.isEmpty || name.localizedCaseInsensitiveContains(search) || bundleId.localizedCaseInsensitiveContains(search)
  }
}

struct AppsTab: View {
  @ObservedObject var model: ControlModel
  let search: String
  let showSetup: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ControlRow(icon: .symbol("square.grid.2x2"), title: ControlTexts.everyApp,
                 detail: model.allowsEveryApp ? ControlTexts.everyAppOn : ControlTexts.everyAppOff,
                 detailColor: model.allowsEveryApp ? Palette.amber : Palette.secondary) {
        Toggle(ControlTexts.everyApp, isOn: Binding(get: { model.allowsEveryApp }, set: { model.setEveryApp($0) }))
          .labelsHidden().toggleStyle(.switch).tint(Palette.sky)
      }
      .padding(.horizontal, rowInset)
      .padding(.vertical, 4)
      .background((model.allowsEveryApp ? Palette.amber : Palette.sky).opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
      Text(ControlTexts.honesty).font(.system(size: 13)).foregroundStyle(Palette.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    // The list says which apps agents may use; macOS separately guards some apps' data, on the Setup tab.
    if model.grantsWaiting {
      HStack(spacing: 8) {
        Text(ControlTexts.grantsWaiting).font(.system(size: 13)).foregroundStyle(Palette.amber)
        Button(ControlTexts.showSetup, action: showSetup).buttonStyle(ChoiceStyle(kind: .plain, compact: true))
      }
    }
    if model.allowsEveryApp {
      if !model.rows.isEmpty {
        Text(ControlTexts.listKept(model.rows.count)).font(.system(size: 13)).foregroundStyle(Palette.secondary)
      }
    } else {
      appList
    }
    if !model.computers.isEmpty {
      ListSection(heading: ControlTexts.computersHeading, note: ControlTexts.computersNote) {
        ForEach(Array(model.computers.enumerated()), id: \.element) { index, name in
          if index > 0 { RowDivider() }
          ControlRow(icon: .symbol("desktopcomputer"), title: name, detail: ControlTexts.computerDetail) {
            Button(ControlTexts.remove) { model.removeComputer(name) }.buttonStyle(ChoiceStyle(kind: .plain, compact: true))
          }
        }
      }
    }
  }

  private var appList: some View {
    let rows = model.rows.filter { $0.matches(search) }
    return ListSection(heading: ControlTexts.appsHeading) {
      if model.rows.isEmpty {
        EmptyState(symbol: "app.dashed", title: ControlTexts.noApps, detail: ControlTexts.noAppsDetail)
      } else if rows.isEmpty {
        EmptyState(symbol: "magnifyingglass", title: ControlTexts.noMatches, detail: search)
      }
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        if index > 0 { RowDivider() }
        VStack(alignment: .leading, spacing: 0) {
          ControlRow(icon: .app(row.bundleId), title: row.name,
                     detail: knowledge(forBundleId: row.bundleId)?.access, identifier: row.bundleId) {
            Button(ControlTexts.remove) { model.remove(row) }.accessibilityLabel("\(ControlTexts.remove) \(row.name)").buttonStyle(ChoiceStyle(kind: .plain, compact: true))
          }
          if isFarReaching(row.bundleId) {
            Label(ControlTexts.farReaching, systemImage: "exclamationmark.triangle.fill")
              .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.amber)
              .padding(.leading, rowIconSide + rowIconGap)
              .padding(.bottom, 11)
          }
        }
      }
    }
  }
}
