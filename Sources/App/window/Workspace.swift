// The window: the app icon's landscape with one line on what is going on, and under it Activity or Settings.

import SwiftUI

// What the headline says, in the order that matters: something the user must do, what an agent does now, or that all
// is ready.
struct Headline: Equatable {
  let title: String
  let detail: String?
  var working = false
  var needsAccessibility = false

  init(accessibility: Bool, needsConfirmation: Bool, use: AgentUse?, clients: [String]) {
    if !accessibility {
      title = ControlTexts.needsAccessibility
      detail = ControlTexts.needsAccessibilityDetail
      needsAccessibility = true
    } else if let use {
      title = ControlTexts.working(readableClientName(use.client) ?? ControlTexts.anAgent, in: use.appName)
      detail = nil
      working = true
    } else {
      title = needsConfirmation ? ControlTexts.waitingForAnswer : ControlTexts.ready
      detail = ControlTexts.connected(clients)
    }
  }
}

private struct Stage: View {
  @ObservedObject var model: ControlModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let headline = model.headline
    HStack(alignment: .bottom, spacing: 14) {
      VStack(alignment: .leading, spacing: 3) {
        Text(headline.title).font(.system(size: 22, weight: .bold, design: .rounded)).lineLimit(2)
          .accessibilityAddTraits([.isHeader, .updatesFrequently])
        if let detail = headline.detail { Text(detail).font(.system(size: 14)).opacity(0.85).lineLimit(2) }
      }
      .shadow(color: Palette.rail.opacity(0.8), radius: 6)
      Spacer(minLength: 0)
      if headline.needsAccessibility {
        Button(ControlTexts.allow, action: model.allowAccessibility).buttonStyle(ChoiceStyle(kind: .onScene))
      }
    }
    .foregroundStyle(.white)
    .padding(.horizontal, contentInset).padding(.bottom, 16)
    .frame(maxWidth: .infinity, minHeight: 148, maxHeight: 148, alignment: .bottomLeading)
    .background {
      Horizon(landscapeOnly: true, sunrise: headline.working ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: headline.working)
        .background(Palette.rail)
        .overlay(LinearGradient(colors: [.clear, Palette.rail.opacity(0.55)], startPoint: .center, endPoint: .bottom))
        .accessibilityHidden(true)
    }
    .clipped()
  }
}

let contentInset: CGFloat = 24

struct Workspace: View {
  @ObservedObject var model: ControlModel
  @ObservedObject var selection: ControlSelection
  var expanded = false

  private var content: some View {
    VStack(alignment: .leading, spacing: 26) {
      WaitingSection(model: model)
      if let problem = model.problem {
        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.coral)
      }
      switch selection.tab {
      case .activity: ActivityTab(model: model)
      case .settings: SettingsTab(model: model)
      }
    }
    .padding(.horizontal, contentInset).padding(.vertical, 20)
    .frame(maxWidth: 720, alignment: .leading)
    .frame(maxWidth: .infinity)
  }

  var body: some View {
    VStack(spacing: 0) {
      Stage(model: model)
      Picker("", selection: $selection.tab) {
        ForEach(ControlTab.allCases) { Text($0.title).tag($0) }
      }
      .labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
      .padding(.vertical, 12)
      Rectangle().fill(Palette.line).frame(height: 1)
      if expanded {
        content
      } else {
        ScrollView { content }.id(selection.tab)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.canvas)
    .tint(Palette.sky)
  }
}

struct ControlView: View {
  @ObservedObject var model: ControlModel
  @ObservedObject var selection: ControlSelection

  var body: some View {
    Workspace(model: model, selection: selection).ignoresSafeArea(.container, edges: .top)
  }
}
