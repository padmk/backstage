import AppKit
import Testing

@testable import App

struct HiddenAppTests {
  @Test func readsTheLibrariesOfAProgram() throws {
    // Universal, for two processors.
    #expect(linkedLibraries(of: "/bin/ls").contains("/usr/lib/libSystem.B.dylib"))
    #expect(linkedLibraries(of: "/etc/hosts").isEmpty)
    #expect(linkedLibraries(of: "/nowhere").isEmpty)
  }

  @Test func tellsAppsBuiltWithSwiftUI() {
    #expect(interfaces(path: "/System/Applications/Weather.app") == [.swiftUI, .iPad])
    #expect(interfaces(path: "/System/Applications/TextEdit.app").isEmpty)
    #expect(interfaces(path: "/System/Applications/Reminders.app") == [.swiftUI, .webKit])
    #expect(interfaces(path: "/Applications/Safari.app").contains(.webKit))
    #expect(interfaces(path: "/nowhere.app").isEmpty)
    #expect(interfaces(path: nil).isEmpty)
  }

  @Test func countsAnAppAsStartedHiddenOnce() {
    StartedHidden.add(-7)
    #expect(StartedHidden.forget(-7))
    #expect(!StartedHidden.forget(-7))
  }

  @Test func hidesAWindowBehindTheFrontOne() {
    let cover = CGRect(x: 100, y: 50, width: 1000, height: 800)
    let place = placeBehind(cover, for: CGSize(width: 560, height: 543))
    #expect(place.map { cover.contains(CGRect(origin: $0, size: CGSize(width: 800, height: 600))) } == true)
    // A sheet wider than its window lies behind it too.
    #expect(place.map { $0.x - 90 > cover.minX } == true)
    #expect(placeBehind(cover, for: CGSize(width: 980, height: 200)) == nil)
  }

  // The app is shown once its windows are behind the front one, and until then they are hidden.
  @Test @MainActor func seesThatAHiddenWindowIsStillElsewhere() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    // Only one that was ordered in once is known to the window server. Nobody sees it, being transparent and behind all others.
    window.alphaValue = 0
    window.orderBack(nil)
    window.orderOut(nil)
    let number = CGWindowID(window.windowNumber)
    var place: CGPoint?
    // The window server hears of it a moment later.
    for _ in 0..<200 where place == nil {
      place = serverWindows().first { $0.id == number && !$0.onScreen }?.frame.origin
      if place == nil { try await Task.sleep(for: .milliseconds(10)) }
    }
    let there = try #require(place)
    #expect(UsersView.stand(at: [number: there]))
    #expect(!UsersView.stand(at: [number: CGPoint(x: there.x + 50, y: there.y)]))
  }

  @Test func comesToAnotherDisplayAtAFreeCorner() {
    let main = CGRect(x: 0, y: 0, width: 3440, height: 1440), left = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
    let size = CGSize(width: 560, height: 543)
    #expect(cornerPlace(for: size, on: main, among: [main, left]) == CGPoint(x: 3438, y: 1438))
    #expect(cornerPlace(for: size, on: left, among: [main, left]) == CGPoint(x: -3118, y: 1438))
    let below = CGRect(x: 0, y: 1440, width: 4000, height: 1440)
    #expect(cornerPlace(for: size, on: main, among: [main, left, below]) == nil)
  }
}

struct CoveredPageTests {
  @Test func looksOutThroughARoundCornerWhenNoEdgeIsFree() {
    let main = CGRect(x: 0, y: 0, width: 3440, height: 1440), left = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
    let size = CGSize(width: 1000, height: 800)
    #expect(peekPlace(for: CGRect(origin: CGPoint(x: 100, y: 100), size: size), behind: [main], on: main, among: [main]) == nil)
    #expect(cornerPeekPlace(for: size, on: main, among: [main, left]) == CGPoint(x: 2940, y: 1040))
    // Not onto the display beside it.
    #expect(cornerPeekPlace(for: size, on: left, among: [main, left]) == CGPoint(x: -3060, y: 1040))
    #expect(cornerPeekPlace(for: size, on: main, among: [main, left, CGRect(x: 3440, y: 0, width: 1920, height: 1080)]) == nil)
  }

  private let screen = CGRect(x: 0, y: 0, width: 3440, height: 1440)

  @Test func measuresWhatShowsOfAWindow() {
    let box = CGRect(x: 100, y: 100, width: 200, height: 100)
    #expect(exposedArea(of: box, under: []) == 20_000)
    #expect(exposedArea(of: box, under: [CGRect(x: 0, y: 0, width: 299, height: 500)]) == 100)
    #expect(exposedArea(of: box, under: [CGRect(x: 0, y: 0, width: 200, height: 500), CGRect(x: 200, y: 0, width: 500, height: 500)]) == 0)
    #expect(isCovered(CGRect(x: 3400, y: 100, width: 200, height: 100), by: [CGRect(x: 3000, y: 0, width: 440, height: 500)], on: [screen]))
    #expect(!isCovered(box, by: [CGRect(x: 0, y: 0, width: 299, height: 500)], on: [screen]))
  }

  @Test func looksOutByOnePointBesideACover() throws {
    let cover = CGRect(x: 0, y: 30, width: 1715, height: 1410), size = CGSize(width: 760, height: 660)
    let place = try #require(peekPlace(for: CGRect(origin: CGPoint(x: 100, y: 100), size: size), behind: [cover], on: screen, among: [screen]))
    #expect(exposedArea(of: CGRect(origin: place, size: size), under: [cover]) == 660)
    // Beside one that covers it, another may still show the desktop.
    let second = try #require(peekPlace(for: CGRect(origin: CGPoint(x: 100, y: 100), size: size), behind: [cover, CGRect(x: 1715, y: 30, width: 1000, height: 1410)], on: screen, among: [screen]))
    #expect(second == CGPoint(x: 1956, y: 405))
  }

  @Test func hasNoPlaceBehindAWindowThatFillsTheScreen() {
    #expect(peekPlace(for: CGRect(x: 100, y: 100, width: 760, height: 660), behind: [screen], on: screen, among: [screen]) == nil)
  }

  // Both edges beside the gap show as little, but only one is reached without crossing it.
  @Test func aWindowDoesNotSlideOverAGapBetweenTheUsersWindows() throws {
    let display = CGRect(x: 0, y: 0, width: 1920, height: 1080), home = CGRect(x: 100, y: 200, width: 600, height: 500)
    let above = [CGRect(x: 1000, y: 0, width: 920, height: 1080), CGRect(x: 0, y: 0, width: 900, height: 1080)]
    let place = try #require(peekPlace(for: home, behind: above, on: display, among: [display]))
    #expect(place.x == 301)
  }

  // macOS puts a window that reaches onto another display on top there.
  @Test func aWindowShowsItsEdgeOnlyOnItsOwnDisplay() throws {
    let main = CGRect(x: 0, y: 0, width: 1920, height: 1080), other = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
    let above = [CGRect(x: 1500, y: 30, width: 420, height: 1050), CGRect(x: 0, y: 30, width: 1480, height: 1050)], size = CGSize(width: 1000, height: 700)
    let place = try #require(peekPlace(for: CGRect(origin: CGPoint(x: 100, y: 100), size: size), behind: above, on: main, among: [main, other]))
    #expect(!CGRect(origin: place, size: size).intersects(other))
  }
}
