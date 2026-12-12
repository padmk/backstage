import SwiftUI

private struct Sidebar: View {
  @ObservedObject var model: ControlModel
  @ObservedObject var selection: ControlSelection

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 9) {
        Horizon().frame(width: 34, height: 34)
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityHidden(true)
        Text(Configuration.appName).font(.system(size: 19, weight: .bold, design: .rounded))
      }
      .padding(.leading, 10)
      .padding(.bottom, 29)
      ForEach(ControlTab.allCases) { tab in
        let current = selection.tab == tab
        Button { selection.tab = tab } label: {
          HStack(spacing: 10) {
            Image(systemName: tab.symbol).frame(width: 20).accessibilityHidden(true)
            Text(tab.title)
            Spacer()
            if tab == .setup && (model.permissionsMissing || model.grantsWaiting) {
              Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.yellow).accessibilityLabel(ControlTexts.permissionAlert)
            }
          }
          .font(.system(size: 14, weight: current ? .semibold : .medium))
          .padding(.horizontal, 12).frame(height: 39)
          .background(current ? Palette.action : Color.clear, in: RoundedRectangle(cornerRadius: 9))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
        .padding(.bottom, 5)
      }
      Spacer(minLength: 20)
      VStack(alignment: .leading, spacing: 7) {
        Text(ControlTexts.scope).foregroundStyle(.white.opacity(0.75)).font(.system(size: 13))
        Label(model.allowsEveryApp ? ControlTexts.everything : ControlTexts.selected,
              systemImage: model.allowsEveryApp ? "exclamationmark.triangle" : "checkmark.shield")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(model.allowsEveryApp ? Color.yellow : Color.white)
      }
      .padding(.horizontal, 9)
      .padding(.bottom, 24)
    }
    .foregroundStyle(.white)
    .padding(.top, 53)
    .padding(.horizontal, 13)
    .frame(width: 194)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(alignment: .bottom) {
      Horizon(landscapeOnly: true).frame(height: 182)
        .mask(LinearGradient(colors: [.clear, .white, .white], startPoint: .top, endPoint: .bottom))
        .padding(.bottom, 82)
        .accessibilityHidden(true)
    }
    .background(Palette.rail)
  }
}

struct Workspace: View {
  @ObservedObject var model: ControlModel
  @ObservedObject var selection: ControlSelection
  var expanded = false
  @State private var filter = ActivityFilter.all
  @State private var search = ""

  private var heading: some View {
    HStack(spacing: 12) {
      Text(selection.tab.title).font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
      Spacer(minLength: 4)
      if selection.tab == .apps && !model.allowsEveryApp {
        if model.rows.count > 6 || !search.isEmpty {
          HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
            TextField(ControlTexts.search, text: $search).textFieldStyle(.plain).help(ControlTexts.searchHint)
            if !search.isEmpty {
              Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).accessibilityLabel(ControlTexts.clearSearch)
            }
          }
          .padding(.horizontal, 10).frame(width: 166, height: 33)
          .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
        }
        Button {
          if chooseApplication(model) { search = "" }
        } label: {
          Label(ControlTexts.add, systemImage: "plus")
        }
        .buttonStyle(ChoiceStyle(kind: .primary))
      } else if selection.tab == .activity {
        Picker(ControlTexts.filter, selection: $filter) {
          ForEach(ActivityFilter.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
      }
    }
    .frame(minHeight: 40)
    .padding(.top, 38).padding(.bottom, 15).padding(.horizontal, 26)
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 23) {
      WaitingSection(model: model)
      if let problem = model.problem {
        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.coral)
      }
      switch selection.tab {
      case .apps: AppsTab(model: model, search: search, showSetup: { selection.tab = .setup })
      case .setup: SetupTab(model: model)
      case .activity: ActivityTab(model: model, filter: filter)
      }
    }
    .padding(.horizontal, 26).padding(.bottom, 24).padding(.top, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  var body: some View {
    HStack(spacing: 0) {
      Sidebar(model: model, selection: selection)
      VStack(spacing: 0) {
        heading
        if expanded {
          content
        } else {
          ScrollView { content }
            .id(selection.tab)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .background(Palette.canvas)
    .tint(Palette.sky)
    .onChange(of: model.allowsEveryApp) { search = "" }
    .onChange(of: selection.tab) { search = "" }
  }
}

struct ControlView: View {
  @ObservedObject var model: ControlModel
  @ObservedObject var selection: ControlSelection

  var body: some View {
    Workspace(model: model, selection: selection).ignoresSafeArea(.container, edges: .top)
  }
}
