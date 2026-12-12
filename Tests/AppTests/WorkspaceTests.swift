@testable import App
import Testing

@Suite struct WorkspaceTests {
  @Test func searchMatchesTheAppOrItsIdentifier() {
    let app = AppRow(bundleId: "com.apple.finder")
    #expect(app.matches(""))
    #expect(app.matches(app.name.uppercased()))
    #expect(app.matches("Apple.FIND"))
    #expect(!app.matches("TextEdit"))
  }

  @Test func eventsKeepTheActorAndTheAccessDecision() {
    #expect(ControlTexts.event("decline", by: ControlTexts.you, target: "Mail") == "You declined access to Mail")
    #expect(ControlTexts.event("used", by: "Codex", target: "Notes") == "Codex used Notes")
    #expect(ControlTexts.event("computer_removed", by: "You", target: "studio") == "You removed studio")
  }

  @Test func activityFiltersKeepChronologyAndCoverTheWholeLog() {
    let events = ["used", "computer_added", "added", "used", "every_app_on", "locked_windows_off", "decline", "once"]
      .enumerated().map { DecisionRecord(id: $0.offset, time: nil, bundleId: "*", decision: $0.element, client: nil) }
    #expect(events.filter(ActivityFilter.all.includes) == events)
    #expect(events.filter(ActivityFilter.usage.includes).map(\.id) == [0, 3])
    #expect(events.filter(ActivityFilter.changes.includes).map(\.id) == [1, 2, 4, 5, 6, 7])
  }
}
