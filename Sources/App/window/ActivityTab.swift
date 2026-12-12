// The Activity tab: the latest answers to approval requests, newest first.

import SwiftUI

private func who(_ client: String?) -> String {
  if client == settingsClient { return ControlTexts.you }
  if client == commandLineClient { return ControlTexts.commandLine }
  return readableClientName(client) ?? ControlTexts.anAgent
}

enum ActivityFilter: CaseIterable {
  case all, usage, changes

  var label: String {
    switch self {
    case .all: ControlTexts.all
    case .usage: ControlTexts.usage
    case .changes: ControlTexts.changes
    }
  }

  func includes(_ record: DecisionRecord) -> Bool {
    switch self {
    case .all: true
    case .usage: record.decision == "used"
    case .changes: record.decision != "used"
    }
  }
}

struct ActivityTab: View {
  @ObservedObject var model: ControlModel

  let filter: ActivityFilter

  var body: some View {
    let records = model.recent.filter(filter.includes)
    ListSection(heading: ControlTexts.recentDecisions, note: ControlTexts.activityNote) {
      if model.recent.isEmpty {
        EmptyState(symbol: "clock", title: ControlTexts.noDecisions, detail: ControlTexts.noDecisionsDetail)
      } else if records.isEmpty {
        EmptyState(symbol: "line.3.horizontal.decrease", title: ControlTexts.noEvents, detail: ControlTexts.noEventsDetail)
      }
      ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
        if index > 0 { RowDivider() }
        let isLockedWindows = record.decision.hasPrefix("locked_windows")
        let isComputer = record.decision.hasPrefix("computer_")
        let target = isLockedWindows ? ControlTexts.windowsWhileLocked : isComputer ? record.bundleId
          : record.bundleId == "*" ? ControlTexts.everyApp : readableAppName(model.appNames[record.bundleId] ?? record.bundleId) ?? record.bundleId
        ControlRow(icon: isLockedWindows ? .symbol("lock.display") : isComputer ? .symbol("desktopcomputer")
                     : record.bundleId == "*" ? .symbol("square.grid.2x2") : .app(record.bundleId),
                   title: ControlTexts.event(record.decision, by: who(record.client), target: target)) {
          if let time = record.time {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
              Text(time.formatted(.relative(presentation: .named)))
                .font(.system(size: 13)).foregroundStyle(Palette.secondary)
                .help(time.formatted(date: .long, time: .standard))
            }
          }
        }
      }
    }
  }
}
