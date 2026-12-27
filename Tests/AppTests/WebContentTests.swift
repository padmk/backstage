import ApplicationServices
import Foundation
import Testing

@testable import App

struct WebContentTests {
  @Test func putsTextAtTheCursorOrTheEnd() {
    #expect(inserted("b", into: "ac", at: CFRange(location: 1, length: 0)) == ("abc", 2))
    #expect(inserted("2nd", into: "first second", at: CFRange(location: 6, length: 6)) == ("first 2nd", 9))
    #expect(inserted(" more", into: "a 🦊", at: nil) == ("a 🦊 more", 9))
    // A selection from before the text changed does not fit it any more.
    #expect(inserted("x", into: "ab", at: CFRange(location: 5, length: 1)) == ("abx", 3))
  }

  // Numbers stand for elements. Chromium presses the very element asked, so a page that listens inside a row hears nothing.
  @Test func findsWhatListensInARow() {
    func innermost(_ tree: [Int: [Int]], pressable: Set<Int>) -> Int? {
      innermostPress(filling: 1, children: { tree[$0] }, takesPress: pressable.contains)
    }
    #expect(innermost([1: [2], 2: [3]], pressable: [1, 2]) == 2)
    #expect(innermost([1: [2], 2: [3], 3: [4]], pressable: [1, 3]) == 3)
    // Only the row itself takes a press.
    #expect(innermost([1: [2], 2: [3]], pressable: [1]) == nil)
    // A button beside something else, such as the one that deletes the row, is never pressed in its place.
    #expect(innermost([1: [2, 3]], pressable: [1, 3]) == nil)
    #expect(innermost([1: [2], 2: [3, 4]], pressable: [1, 4]) == nil)
    // A tree that answers with itself ends.
    #expect(innermost([1: [1]], pressable: []) == nil)
  }

  @Test func knowsAFractionThePageKeepsAsAFloat() {
    #expect(isSameOnPage(Double(Float(0.3)), 0.3))
    #expect(!isSameOnPage(0.3, 0.31))
  }

  @Test func countsTheStepsLeft() {
    #expect(pageSteps(from: 11, to: 75, step: 1) == 64)
    #expect(pageSteps(from: 0.1, to: 0.75, step: 0.05) == 13)
    #expect(pageSteps(from: 75, to: 75, step: 1) == 0)
    #expect(pageSteps(from: 0, to: 1e300, step: 1e-9) == Int(Int32.max))
  }

  // A space would open the list over the user's work.
  @Test func choosesByWhatComesBeforeTheFirstSpace() {
    #expect(optionLetters("Green", in: .chromium) == "Green")
    #expect(optionLetters("Green", in: .webKit) == "Green")
    // The first word alone could choose New Jersey.
    #expect(optionLetters("New York", in: .chromium) == "New York")
    #expect(optionLetters("New York", in: .webKit) == nil)
    #expect(optionLetters(" Odd", in: .chromium) == nil)
    #expect(optionLetters("", in: .chromium) == nil)
  }

  @Test func takesASpaceThatDoesNotBreakForASpace() {
    #expect(saysSame("bold text\u{A0}", "bold text "))
    #expect(saysSame("one\u{A0}and. \u{A0}Two", "one and.  Two"))
    #expect(!saysSame("1234", "123456"))
    #expect(saysSame("one\n\ntwo", "one\ntwo", isFormatted: true))
    #expect(!saysSame("one\n\ntwo", "one\ntwo"))
    #expect(!saysSame("onetwo", "one\ntwo", isFormatted: true))
  }
}

// A covered window is moved for a moment to get its page, which the user may see, so one without a page is tried once a minute.
struct PageSearchTests {
  // The time nearly always runs out during a look at a page that answers slowly.
  @Test func aLookCutShortByTheEndStillCountsAsATry() {
    let page = pageComes(within: 0.2, until: .distantFuture) { limit in
      while Date() < limit { usleep(1000) }
      return .inconclusive
    }
    #expect(!page.isThere)
    #expect(page.hadItsTime)
  }

  @Test func aHurriedCallerHasNotTriedIt() {
    let page = pageComes(within: 10, until: Date().addingTimeInterval(0.1)) { _ in .absent }
    #expect(!page.isThere)
    #expect(!page.hadItsTime)
  }

  @Test func endsWithThePage() {
    var looks = 0
    let started = Date()
    let page = pageComes(within: 5, until: .distantFuture) { _ in
      looks += 1
      return looks < 3 ? .absent : .found(AXUIElementCreateSystemWide())
    }
    #expect(page.isThere)
    #expect(looks == 3)
    #expect(Date().timeIntervalSince(started) < 4)
  }

  // A window that comes into view minutes after it was read covered still has its page to build.
  @Test func ageDoesNotEndTheNoteOfAWindowWithoutItsPage() {
    let number = CGWindowID.max, now = ProcessInfo.processInfo.systemUptime
    defer { clearFrameOnly(number) }
    #expect(frameOnly(number, at: now) == .never)
    noteFrameOnly(number, at: now)
    #expect(frameOnly(number, at: now + 1) == .lately)
    #expect(frameOnly(number, at: now + 600) == .longAgo)
    noteFrameOnly(number - 1, at: now + 600)
    defer { clearFrameOnly(number - 1) }
    #expect(frameOnly(number, at: now + 600) == .longAgo)
  }
}

struct FullScreenTests {
  @Test func tellsAToolbarFromAWindow() {
    let full = CGRect(x: 0, y: 0, width: 3440, height: 1440)
    #expect(isFullScreenStrip(CGRect(x: 0, y: 30, width: 3440, height: 41), over: full))
    #expect(!isFullScreenStrip(CGRect(x: 900, y: 300, width: 400, height: 200), over: full))
    #expect(!isFullScreenStrip(full, over: full))
    // Chrome's page begins below its tabs and toolbar.
    let page = CGRect(x: 0, y: 88, width: 3440, height: 1352)
    #expect(isFullScreenStrip(CGRect(x: 0, y: 0, width: 3440, height: 41), over: page))
    #expect(isFullScreenStrip(CGRect(x: 0, y: 41, width: 3440, height: 47), over: page))
    #expect(isFullScreenStrip(CGRect(x: 0, y: 0, width: 3440, height: 124), over: page))
    // One on another display lies over nothing in full screen.
    #expect(!isFullScreenStrip(CGRect(x: 3440, y: 30, width: 3440, height: 41), over: full))
    #expect(!isFullScreenStrip(CGRect(x: 0, y: -900, width: 3440, height: 41), over: full))
  }
}

struct SystemDialogTests {
  @Test func tellsACrashNoticeFromAPermission() {
    let buttons = ["Report…", "Ignore", "Reopen"]
    #expect(isCrashNotice("Backstage Electron Trial quit unexpectedly.", buttons: buttons))
    #expect(!isCrashNotice("“Terminal” would like to access files in your Documents folder.", buttons: buttons))
    #expect(!isCrashNotice(" quit unexpectedly.", buttons: buttons))
    #expect(!isCrashNotice("", buttons: buttons))
    // An app writes part of what a permission prompt says, but none of its buttons.
    #expect(!isCrashNotice("Notes quit unexpectedly.", buttons: ["Don’t Allow", "Allow"]))
    // One language alone counts.
    #expect(!isCrashNotice("Aplikacja Notatki nieoczekiwanie zakończyła pracę.", buttons: buttons))
  }

  @Test func fitsASentenceWithNamesInIt() {
    #expect(fits("Notes quit unexpectedly while using the Sketch plug-in.", pattern: "%1$@ quit unexpectedly while using the %2$@ plug-in."))
    #expect(!fits("Notes quit unexpectedly.", pattern: "%1$@ quit unexpectedly while using the %2$@ plug-in."))
    #expect(!fits("anything", pattern: "Reopen"))
  }
}
