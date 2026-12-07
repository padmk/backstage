// Windows as the window server lists them while the screen is locked: only ordinary windows of the app on screen,
// with bounds that can be captured.

@testable import App
import CoreGraphics
import Foundation
import Testing

@Suite struct LockedWindowTests {
  private func info(_ bounds: CGRect, pid: pid_t = 42) -> [String: Any] {
    [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: true,
     kCGWindowNumber as String: CGWindowID(7), kCGWindowName as String: "Main",
     kCGWindowBounds as String: bounds.dictionaryRepresentation]
  }

  @Test func anOrdinaryWindowIsListed() {
    let window = lockedWindow(info(CGRect(x: 10, y: 20, width: 800, height: 600)), pid: 42)
    #expect(window?.number == 7)
    #expect(window?.title == "Main")
    #expect(lockedWindow(info(CGRect(x: 10, y: 20, width: 800, height: 600)), pid: 43) == nil)
  }

  @Test func boundsBeyondAnyScreenOrTooLargeToCaptureCountAsNone() {
    #expect(lockedWindow(info(CGRect(x: 0, y: 0, width: 1e9, height: 600)), pid: 42) == nil)
    #expect(lockedWindow(info(CGRect(x: -1e12, y: 0, width: 800, height: 600)), pid: 42) == nil)
    #expect(lockedWindow(info(CGRect(x: 0, y: 0, width: 100_000, height: 600)), pid: 42) == nil)
    #expect(lockedWindow(info(CGRect(x: 0, y: 0, width: 1, height: 600)), pid: 42) == nil)
  }
}
