// How long record_audio records: what was asked, within its limits and within the time the client still waits; and
// the name of its file, which stays one name inside the recording's own folder.

@testable import App
import Testing

@Suite struct StateRecordingTests {
  @Test func withoutADeadlineTheAskedTimeHoldsWithinTheLimits() {
    #expect(recordingLimit(requested: nil, timeLeft: nil) == 60)
    #expect(recordingLimit(requested: 30, timeLeft: nil) == 30)
    #expect(recordingLimit(requested: 0.1, timeLeft: nil) == 1)
    #expect(recordingLimit(requested: 1000, timeLeft: nil) == maxRecordingSeconds)
  }

  @Test func aRecordingEndsBeforeTheClientGivesUp() {
    #expect(recordingLimit(requested: 180, timeLeft: 199) == 180)
    // After a wait for the app's lock, the time left decides, with room for the press to settle and the file to close.
    #expect(recordingLimit(requested: 180, timeLeft: 120) == 110)
    #expect(recordingLimit(requested: 60, timeLeft: 30) == 20)
  }

  @Test func tooLittleTimeLeftRecordsNothing() {
    #expect(recordingLimit(requested: 60, timeLeft: 10.5) == nil)
    #expect(recordingLimit(requested: 60, timeLeft: -5) == nil)
    #expect(recordingLimit(requested: 60, timeLeft: 11) == 1)
  }

  @Test func theFileNameIsOneNameInsideTheRecordingsFolder() {
    #expect(recordingFileName(appName: "Signal", bundleId: "org.whispersystems.signal-desktop", timestamp: "T") == "Signal T.m4a")
    #expect(recordingFileName(appName: "../../Library/x", bundleId: "a.b", timestamp: "T") == "Library-x T.m4a")
    #expect(recordingFileName(appName: "A/B:C\\D\nE", bundleId: "a.b", timestamp: "T") == "A-B-C-D-E T.m4a")
    #expect(recordingFileName(appName: "/..", bundleId: "com.example.app", timestamp: "T") == "com.example.app T.m4a")
    #expect(recordingFileName(appName: "", bundleId: "", timestamp: "T") == "Recording T.m4a")
    #expect(recordingFileName(appName: String(repeating: "x", count: 500), bundleId: "a.b", timestamp: "T") == String(repeating: "x", count: 120) + " T.m4a")
    // A separator a combining mark follows is one character with the mark, and is replaced all the same.
    let marked = recordingFileName(appName: "a/\u{301}../b", bundleId: "a.b", timestamp: "T")
    #expect(!marked.unicodeScalars.contains("/"))
    // A name of many-byte characters stays within the file system's limit for one name.
    #expect(recordingFileName(appName: String(repeating: "\u{1F600}", count: 200), bundleId: "a.b", timestamp: "T").utf8.count <= 255)
  }
}
