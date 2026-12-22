@testable import App
import Foundation
import Testing

@Suite struct WorkspaceTests {
  @Test func eventsNameWhoDidWhat() {
    #expect(ControlTexts.event("used", by: "Codex", target: "Notes") == "Codex used Notes")
    #expect(ControlTexts.event("excluded", by: ControlTexts.you, target: "Photos") == "You excluded Photos")
    // From the log of a version that kept a list.
    #expect(ControlTexts.event("computer_removed", by: "You", target: "studio") == "You removed studio")
  }

  @Test func theHeadlineSaysWhatMattersFirst() {
    let use = AgentUse(client: "claude-code", bundleId: "com.apple.Notes", appName: "Notes", time: Date())
    #expect(Headline(accessibility: false, needsConfirmation: true, use: use, clients: []).needsAccessibility)
    let working = Headline(accessibility: true, needsConfirmation: true, use: use, clients: ["Codex"])
    #expect(working.title == "Claude Code is working in Notes" && working.working)
    #expect(Headline(accessibility: true, needsConfirmation: true, use: nil, clients: []).title == ControlTexts.waitingForAnswer)
    let ready = Headline(accessibility: true, needsConfirmation: false, use: nil, clients: ["Codex", "Zed"])
    #expect(ready.title == ControlTexts.ready && ready.detail == "Codex and Zed are connected.")
  }
}
