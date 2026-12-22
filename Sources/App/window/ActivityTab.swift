// The Activity tab: which agent used which app, and what the user changed, newest first.

import SwiftUI

private func who(_ client: String?) -> String {
  client == settingsClient ? ControlTexts.you : readableClientName(client) ?? ControlTexts.anAgent
}

struct ActivityTab: View {
  @ObservedObject var model: ControlModel

  var body: some View {
    if model.recent.isEmpty {
      EmptyState(symbol: "cursorarrow.motionlines", title: ControlTexts.noActivity, detail: ControlTexts.noActivityDetail)
        .padding(.top, 40)
    } else {
      ListSection(note: ControlTexts.activityNote) {
        ForEach(Array(model.recent.enumerated()), id: \.element.id) { index, record in
          if index > 0 { RowDivider() }
          let isApp = record.bundleId.contains(".") && !record.event.hasPrefix("computer_")
          let target = readableAppName(model.appNames[record.bundleId] ?? record.bundleId) ?? record.bundleId
          ControlRow(icon: isApp ? .app(record.bundleId) : .symbol("slider.horizontal.3"),
                     title: ControlTexts.event(record.event, by: who(record.client), target: target)) {
            if let time = record.time {
              TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(time.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                  .font(.system(size: 13)).foregroundStyle(Palette.secondary).monospacedDigit()
                  .help(time.formatted(date: .long, time: .standard))
              }
            }
          }
        }
      }
    }
  }
}
