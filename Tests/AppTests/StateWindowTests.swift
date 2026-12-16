// Window arithmetic and decisions that need no live app: where set_window's layouts put a window, and when a
// pressed close button counts as having closed the window.

@testable import App
import CoreGraphics
import Foundation
import Testing

@Suite struct RequestedFrameTests {
  // A finite frame too large for any screen would reach the window and then trap when the reply rounds it to Int.
  @Test func aFrameBeyondAnyScreenIsRefusedBeforeItReachesTheWindow() throws {
    for box: [String: Any] in [["x": 0, "y": 0, "width": 1e100, "height": 300], ["x": -1e19, "y": 0, "width": 400, "height": 300]] {
      helperError("invalid_request") { try requestedFrame(box) }
    }
    #expect(try requestedFrame(["x": -1920, "y": 25, "width": 800, "height": 600]) == CGRect(x: -1920, y: 25, width: 800, height: 600))
  }

  // JSON true and false arrive as numbers; as a coordinate they would move the window to 1 or 0.
  @Test func trueOrFalseIsNoCoordinate() {
    // try?: the texts are valid JSON; nil would fail the checks below anyway.
    let decoded = { (text: String) -> Any? in try? JSONSerialization.jsonObject(with: Data(text.utf8)) }
    helperError("invalid_request") { try requestedFrame(decoded(#"{"x": true, "y": 25, "width": 800, "height": 600}"#)) }
    helperError("invalid_request") { try requestedFrame(decoded(#"{"x": 0, "y": 0, "width": 800, "height": false}"#)) }
  }

  @Test func aReplyRoundsAnyValueWithoutTrapping() {
    #expect(wholePoints(1e100) == Int(maxScreenCoordinate))
    #expect(wholePoints(-1e100) == -Int(maxScreenCoordinate))
    #expect(wholePoints(.nan) == 0)
    #expect(wholePoints(799.6) == 800)
  }
}

@Suite struct StateWindowTests {
  // A display left of and above the main one, with a 25-point menu bar at the top and an 80-point Dock at the bottom,
  // and an odd size so halves and thirds fall between points.
  private let visible = CGRect(x: -1921, y: -1105, width: 1921, height: 1081 - 25 - 80)
  private let current = CGRect(x: -1500, y: -900, width: 800, height: 600)

  private func frame(_ name: String) throws -> CGRect { try layoutFrame(name, current: current, on: visible) }

  private func expectInside(_ rect: CGRect) {
    let slack: CGFloat = 0.001
    #expect(rect.minX >= visible.minX - slack && rect.maxX <= visible.maxX + slack)
    #expect(rect.minY >= visible.minY - slack && rect.maxY <= visible.maxY + slack)
  }

  private func expectTiles(_ names: [String], columns: Int, rows: Int) throws {
    let frames = try names.map(frame)
    frames.forEach(expectInside)
    let area = frames.reduce(0) { $0 + $1.width * $1.height }
    #expect(abs(area - visible.width * visible.height) < 0.001)
    for (index, rect) in frames.enumerated() {
      for other in frames[(index + 1)...] {
        let overlap = rect.intersection(other)
        #expect(overlap.isNull || overlap.width * overlap.height < 0.001)
      }
    }
    #expect(Set(frames.map(\.minX)).count == columns && Set(frames.map(\.minY)).count == rows)
  }

  @Test func halvesQuartersAndThirdsTileTheVisibleAreaWithoutGaps() throws {
    try expectTiles(["left_half", "right_half"], columns: 2, rows: 1)
    try expectTiles(["top_half", "bottom_half"], columns: 1, rows: 2)
    try expectTiles(["top_left", "top_right", "bottom_left", "bottom_right"], columns: 2, rows: 2)
    try expectTiles(["left_third", "center_third", "right_third"], columns: 3, rows: 1)
    try expectTiles(["left_third", "right_two_thirds"], columns: 2, rows: 1)
    try expectTiles(["left_two_thirds", "right_third"], columns: 2, rows: 1)
    #expect(try abs(frame("left_half").maxX - frame("right_half").minX) < 0.001)
    #expect(try abs(frame("center_third").maxX - frame("right_third").minX) < 0.001)
    #expect(try abs(frame("top_left").maxY - frame("bottom_left").minY) < 0.001)
  }

  @Test func maximizeFillsTheVisibleAreaAndCenterKeepsTheSize() throws {
    #expect(try frame("maximize") == visible)
    let centered = try frame("center")
    expectInside(centered)
    #expect(centered.size == current.size)
    #expect(abs(centered.midX - visible.midX) < 0.001 && abs(centered.midY - visible.midY) < 0.001)
  }

  @Test func centerShrinksAWindowLargerThanTheVisibleArea() throws {
    let centered = try layoutFrame("center", current: CGRect(x: 0, y: 0, width: 4000, height: 3000), on: visible)
    #expect(centered == visible)
  }

  @Test func anUnknownLayoutIsRefused() {
    #expect(throws: HelperError.self) { try frame("left_quarter") }
  }

  private func closed(wasOnScreen: Bool = true, inWindowServer: Bool = true, onScreen: Bool = true,
                      inAccessibility: Bool? = true, minimized: Bool = false, appHidden: Bool = false) -> Bool {
    windowHasClosed(WindowAfterClose(wasOnScreen: wasOnScreen, inWindowServer: inWindowServer, onScreen: onScreen,
                                     inAccessibility: inAccessibility, minimized: minimized, appHidden: appHidden))
  }

  @Test func aWindowTheAppKeepsHiddenAfterClosingCountsAsClosed() {
    #expect(closed(inWindowServer: false))
    // Kept in the window server, no longer drawn and no longer listed by the app, as Music does.
    #expect(closed(onScreen: false, inAccessibility: false))
    // Still listed by the app, but no longer drawn.
    #expect(closed(onScreen: false, inAccessibility: true))
  }

  @Test func aWindowStillThereOrOnlyMinimizedOrHiddenHasNotClosed() {
    #expect(!closed())
    #expect(!closed(onScreen: false, minimized: true))
    #expect(!closed(onScreen: false, inAccessibility: false, appHidden: true))
    #expect(!closed(onScreen: false, inAccessibility: nil, appHidden: true))
    // A window that was not drawn before the press says nothing by not being drawn after it.
    #expect(!closed(wasOnScreen: false, onScreen: false, inAccessibility: true))
    #expect(!closed(wasOnScreen: false, onScreen: false, inAccessibility: nil))
    #expect(closed(wasOnScreen: false, onScreen: false, inAccessibility: false))
  }
}

// What set_window reports once it has read the window back: a refused write or a state that cannot be read never
// passes for a verified change.
@Suite struct WindowChangeReportTests {
  private let target = CGRect(x: 100, y: 100, width: 800, height: 600)
  private let before = CGRect(x: 300, y: 200, width: 640, height: 480)

  @Test func aStateReachedIsVerifiedEvenWhenTheWriteReportedAnError() throws {
    let reply = try windowFlagReport("minimized", wanted: false, value: false, written: .failure, doing: "bringing the window back")
    #expect(reply["verified"] as? Bool == true)
    #expect(reply["minimized"] as? Bool == false)
  }

  @Test func aRefusedWriteThatChangedNothingFails() {
    helperError("action_failed") { try windowFlagReport("fullscreen", wanted: false, value: true, written: .failure, doing: "leaving full screen") }
    helperError("stale_element") { try windowFlagReport("minimized", wanted: false, value: nil, written: .invalidUIElement, doing: "bringing the window back") }
  }

  // A window that closed or stopped answering reads as no value; false would have matched a wish for false.
  @Test func aStateThatCannotBeReadBackIsUnknown() {
    helperError("outcome_unknown") { try windowFlagReport("minimized", wanted: false, value: nil, written: .success, doing: "bringing the window back") }
    helperError("outcome_unknown") { try windowFlagReport("fullscreen", wanted: false, value: nil, written: .success, doing: "leaving full screen") }
  }

  @Test func anAcceptedWriteTheWindowDidNotFollowIsUnverified() throws {
    let reply = try windowFlagReport("minimized", wanted: true, value: false, written: .success, doing: "minimizing the window")
    #expect(reply["verified"] as? Bool == false)
    #expect(reply["minimized"] as? Bool == false)
  }

  @Test func aRefusedMoveThatLeftTheWindowInPlaceFails() {
    helperError("action_failed") { try frameReport(requested: target, before: before, after: before, refused: .failure) }
    helperError("outcome_unknown") { try frameReport(requested: target, before: before, after: before, refused: .cannotComplete) }
  }

  @Test func aPartlyRefusedMoveNamesTheRefusalInsteadOfTheAppsPlacement() throws {
    let moved = CGRect(origin: target.origin, size: before.size)
    let reply = try frameReport(requested: target, before: before, after: moved, refused: .failure)
    #expect(reply["verified"] as? Bool == false)
    #expect((reply["adjusted"] as? String)?.contains("refused") == true)
    let kept = try frameReport(requested: target, before: before, after: moved, refused: nil)
    #expect((kept["adjusted"] as? String)?.hasPrefix("size:") == true)
  }

  @Test func aReachedFrameIsVerifiedWhateverTheWritesSaid() throws {
    #expect(try frameReport(requested: target, before: before, after: target, refused: .failure)["verified"] as? Bool == true)
    #expect(try frameReport(requested: target, before: before, after: target, refused: nil)["adjusted"] == nil)
  }
}

// A click through the system lands on whatever window is on top; only the window asked for may be there.
@Suite struct ForegroundClickTests {
  private func info(pid: Int, number: Int, owner: String) -> [String: Any] {
    [kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: number, kCGWindowOwnerName as String: owner,
     kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 400, "Height": 300] as [String: CGFloat]]
  }

  @Test func anotherWindowOfTheSameAppOnTopIsRefused() {
    let windows = [info(pid: 42, number: 7, owner: "Notes"), info(pid: 42, number: 9, owner: "Notes")]
    let point = CGPoint(x: 100, y: 100)
    #expect(coveringWindowProblem(windows, at: point, pid: 42, window: 7) == nil)
    #expect(coveringWindowProblem(windows, at: point, pid: 42, window: 9) != nil)
    // Without the window's number, what is on top cannot be told apart.
    #expect(coveringWindowProblem(windows, at: point, pid: 42, window: nil) != nil)
    #expect(coveringWindowProblem([info(pid: 43, number: 7, owner: "Mail")], at: point, pid: 42, window: 7)?.hasPrefix("Mail") == true)
  }

  // An element whose window cannot be read is refused for a click through the system, which would check another window.
  @Test func anElementWithoutItsOwnWindowGetsNoForegroundClick() throws {
    helperError("action_failed") { _ = try clickWindow(own: String?.none, foreground: true) }
    #expect(try clickWindow(own: String?.none, foreground: false) == nil)
    #expect(try clickWindow(own: "window 7", foreground: true) == "window 7")
  }

  // The menu check runs right before each button goes down, so a Share button the first press brought under the
  // point stops the next one, and the press that went down comes up.
  @Test func aMenuDenialAfterAPressStopsTheNextOne() {
    var posted: [String] = []
    var menuChecks = 0
    var windowChecks = 0
    helperError("not_allowed") {
      try pressThroughSystem(count: 3, events: { ("down \($0)", "up \($0)") }, menuCheck: {
        menuChecks += 1
        if menuChecks == 2 { throw HelperError(code: "not_allowed", message: "A Share button is under the point now.") }
      }, windowCheck: { windowChecks += 1 }, post: { event, _ in posted.append(event) })
    }
    #expect(posted == ["down 1", "up 1"])
    #expect(menuChecks == 2 && windowChecks == 1)
  }
}

// screenshot captures the window asked for, also when another window of the app has the same frame and title.
@Suite struct CaptureMatchTests {
  private let frame = CGRect(x: 100, y: 100, width: 800, height: 600)

  private func pick(_ candidates: [CaptureCandidate], number: CGWindowID?, title: String? = "") -> Int? {
    // try?: nil stands for window_not_found, the only error it gives.
    try? captureMatch(candidates, number: number, frame: frame, title: title).get()
  }

  @Test func theWindowNumberDecidesBetweenTwinWindows() {
    let twins = [CaptureCandidate(number: 11, frame: frame, title: ""),
                 CaptureCandidate(number: 12, frame: frame, title: "")]
    #expect(pick(twins, number: 12) == 1)
    #expect(pick(twins, number: 11) == 0)
    // A number no candidate has is not replaced by a window that looks alike.
    #expect(pick(twins, number: 13) == nil)
  }

  @Test func missingTitlesCannotIdentifyAnUntitledWindow() {
    let unknown = CaptureCandidate(number: 11, frame: frame, title: nil)
    let empty = CaptureCandidate(number: 12, frame: frame, title: "")
    #expect(pick([empty], number: nil, title: nil) == nil)
    #expect(pick([unknown], number: nil, title: "") == nil)
    #expect(pick([unknown], number: nil, title: nil) == nil)
    #expect(pick([unknown, empty], number: nil, title: "") == nil)
    #expect(pick([unknown], number: 11, title: nil) == 0)
  }

  @Test func withoutANumberAnUntitledWindowMatchesByItsEmptyTitle() {
    let windows = [CaptureCandidate(number: 11, frame: frame, title: ""),
                   CaptureCandidate(number: 12, frame: frame, title: "Notes")]
    #expect(pick(windows, number: nil, title: "") == 0)
    #expect(pick(windows, number: nil, title: "Notes") == 1)
    let tie = [CaptureCandidate(number: 11, frame: frame, title: ""),
               CaptureCandidate(number: 12, frame: frame, title: "")]
    #expect(pick(tie, number: nil) == nil)
    #expect(pick(tie + [windows[1]], number: nil) == nil)
    #expect(pick(windows, number: nil, title: "Unknown") == nil)
    #expect(pick([windows[1]], number: nil, title: "Unknown") == nil)
  }
}
