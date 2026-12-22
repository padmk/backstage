// Windows as the window server lists them while the screen is locked: only ordinary windows of the app on screen,
// with bounds that can be captured.

@testable import App
import CoreGraphics
import Foundation
import Testing

@Suite struct LockedWindowTests {
  private func info(_ bounds: CGRect, pid: pid_t = 42, number: CGWindowID = 7, title: String = "Main", onScreen: Bool = true) -> [String: Any] {
    [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: onScreen,
     kCGWindowNumber as String: number, kCGWindowName as String: title,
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

  // The bounds are the ones macOS 27.2 listed for an alert's sheet on a locked screen.
  @Test func aClickOnASheetGoesToTheSheetAndNotToItsGlass() throws {
    let main = info(CGRect(x: 300, y: 808, width: 400, height: 332), number: 3)
    let glass = info(CGRect(x: 295, y: 851, width: 410, height: 246), number: 2, title: "")
    let sheet = CGRect(x: 370, y: 926, width: 260, height: 96)
    let windows = lockedWindows(in: [info(sheet, number: 1, title: "", onScreen: false), glass, main], pid: 42)
    #expect(windows.map(\.number) == [2, 3])
    #expect(windows.map(\.inputNumber) == [1, 3])
    #expect(windows.first?.target.origin == sheet.origin)

    // A closed window that is not centered in it, or is another app's, is not its content.
    let elsewhere = info(sheet.offsetBy(dx: 20, dy: 0), number: 1, title: "", onScreen: false)
    let foreign = info(sheet, pid: 43, number: 1, title: "", onScreen: false)
    #expect(lockedWindows(in: [elsewhere, foreign, glass, main], pid: 42).map(\.inputNumber) == [2, 3])
  }
}
