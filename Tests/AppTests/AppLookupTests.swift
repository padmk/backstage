// Which app a name stands for, among those that run and those that are installed.

@testable import App
import Foundation
import Testing

@Suite struct AppLookupTests {
  @Test func aNameTakesEveryRunningAppItFits() {
    let apps = [
      RunningCopy(pid: 10, name: "Editor", bundleId: "com.example.editor", path: "/Applications/Editor.app"),
      RunningCopy(pid: 11, name: "Editor", bundleId: "com.example.editor", path: "/Users/me/Old/Editor.app"),
      RunningCopy(pid: 12, name: "Voice Memos", bundleId: "com.example.memos", path: "/Applications/VoiceMemos.app"),
      // One that calls itself what another is by its bundle id.
      RunningCopy(pid: 13, name: "com.example.memos"),
    ]
    func pids(_ query: String) -> [pid_t] { copies(of: query, among: apps).map(\.pid) }
    #expect(pids("editor") == [10, 11])
    #expect(pids("com.example.Editor") == [10, 11])
    #expect(pids("11") == [11])
    #expect(pids("Voice Memos") == [12] && pids("voicememos") == [12] && pids("com.example.memos") == [12])
    #expect(pids("Edit").isEmpty)
  }

  @Test func anInstalledAppIsFoundInTheFoldersOfItsMaker() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("app-lookup-\(UUID().uuidString)")
    // A folder left behind in the temporary one only takes space.
    defer { try? FileManager.default.removeItem(at: root) }
    func make(_ path: String, id: String, name: String) throws {
      let contents = root.appendingPathComponent("\(path)/Contents")
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL"], format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    }
    try make("Maker/Synth 8/Synth 8.app", id: "com.example.synth", name: "Synth")
    try make("Notes Studio.app", id: "com.example.notes", name: "Notes Studio")
    try make("One/Twin.app", id: "com.example.twin1", name: "Twin")
    try make("Two/Twin.app", id: "com.example.twin2", name: "Twin")
    // A part of another app is none of its own.
    try make("Notes Studio.app/Contents/Library/Agent.app", id: "com.example.agent", name: "Agent")
    func find(_ query: String) throws -> String { try searchedApp(query, in: [root.path, root.path + "/missing"]).lastPathComponent }
    #expect(try find("synth 8") == "Synth 8.app" && find("Synth") == "Synth 8.app")
    let similar = helperError("app_not_found") { try find("Notes") }
    #expect(similar?.message.contains("Notes Studio (com.example.notes)") == true)
    let twins = helperError("ambiguous") { try find("Twin") }
    #expect(twins?.message.contains("com.example.twin1") == true && twins?.message.contains("com.example.twin2") == true)
    helperError("app_not_found") { try find("Agent") }
  }

  // It is the user who waits in front of it, so no kind of reply leaves it out.
  @Test func aSystemDialogIsToldInEveryKindOfReply() throws {
    let dialog: JSON = ["shown_by": "UserNotificationCenter", "text": ["Terminal wants access."], "buttons": ["Don’t Allow", "Allow"], "note": "Tell them."]
    let line = "[Shown by macOS over everything (UserNotificationCenter): \"Terminal wants access.\" Buttons: Don’t Allow, Allow. Tell them.]"
    let failed = try #require(adding([dialog], to: ["id": 1, "error": ["code": "timeout", "message": "Too late."]])["error"] as? JSON)
    #expect(failed["code"] as? String == "timeout" && failed["message"] as? String == "Too late.\n" + line)
    #expect((adding([dialog], to: ["result": ["tree": "1 Window"]])["result"] as? JSON)?["tree"] as? String == "1 Window\n" + line)
    #expect(adding([dialog], to: ["result": "Text"])["result"] as? String == "Text\n" + line)
    #expect(((adding([dialog], to: ["result": ["verified": true]])["result"] as? JSON)?["system_dialogs"] as? [JSON])?.count == 1)
  }

  // A later step would build on what is wrong, but not every operation can read its result back.
  @Test func aPlanStopsWhereAnOperationReadBackSomethingElse() {
    func code(_ tool: String, _ outcome: JSON) -> String? { planFailure(of: tool, outcome: outcome)?["code"] as? String }
    #expect(code("run_operation", ["verified": false, "cells": [["cell": "B2", "verified": false] as JSON]]) == "value_differs")
    #expect(code("run_operation", ["verified": false, "differs": ["body"]]) == "value_differs")
    #expect(code("run_operation", ["verified": false, "sent": true, "check": "The chat list did not confirm the message."]) == nil)
    #expect(code("run_operation", ["verified": true]) == nil && code("run_operation", ["documents": [JSON]()]) == nil)
    #expect(code("press", ["verified": false]) == nil)
    #expect(code("set_value", ["verified": false, "value": "12"]) == "value_differs")
    #expect(code("type_text", ["verified": false, "note": "The field cannot be read any more."]) == "outcome_unknown")
  }
}
