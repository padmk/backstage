// Which of the user's windows come up again after an app put one of its own over them.

@testable import App
import AppKit
import Synchronization
import Testing

@Suite struct WindowOrderTests {
  private let agentsApp: pid_t = 9
  private let left = CGRect(x: 0, y: 0, width: 100, height: 100), right = CGRect(x: 200, y: 0, width: 100, height: 100)

  private func order(_ windows: (CGWindowID, pid_t, CGRect)...) -> WindowOrder {
    WindowOrder(windows: windows.map { WindowOrder.Window(number: $0.0, pid: $0.1, bounds: $0.2) })
  }

  private func raised(_ before: WindowOrder, _ after: WindowOrder) -> [CGWindowID] { before.toRaise(over: agentsApp, in: after).map(\.number) }

  @Test func aWindowTheAppsOwnCameOverIsRaised() {
    #expect(raised(order((1, 1, left), (9, 9, left)), order((9, 9, left), (1, 1, left))) == [1])
    // A dialog that was not there before.
    #expect(raised(order((1, 1, left), (2, 2, right)), order((10, 9, right), (1, 1, left), (2, 2, right))) == [2])
  }

  // Becoming the main window of its app raises a window right below the app in front.
  @Test func aWindowGetsTheKeysOnlyWhereNothingNewShows() {
    let wide = CGRect(x: 0, y: 0, width: 300, height: 100)
    // Under the window in front, whatever lies between them.
    #expect(order((1, 1, left), (2, 2, wide), (9, 9, left)).showsTheSame(raising: 9, front: 1))
    #expect(!order((1, 1, left), (2, 2, wide), (9, 9, right)).showsTheSame(raising: 9, front: 1))
    // Over another window of its own app counts as well.
    #expect(!order((1, 1, left), (10, 9, right), (9, 9, right)).showsTheSame(raising: 9, front: 1))
    #expect(order((1, 1, left), (9, 9, right), (2, 2, wide)).showsTheSame(raising: 9, front: 1))
    // On another Space, hidden or in the Dock.
    #expect(order((1, 1, left)).showsTheSame(raising: 9, front: 1))
  }

  // Another window of the app in front may lie behind other apps' and hides nothing there.
  @Test func onlyTheWindowOnTopIsLeftOutOfTheCover() {
    let screen = CGRect(x: 0, y: 0, width: 300, height: 100), user = order((1, 1, left), (2, 2, CGRect(x: 100, y: 0, width: 200, height: 100)), (3, 1, screen))
    #expect(user.staysOnTop(of: 1) == [left])
    #expect(partsToCover([right], on: [screen], front: user.staysOnTop(of: 1), pointer: .zero)?.count == 1)
    #expect(user.staysOnTop(of: nil) == [])
  }

  @Test func theCoverLiesOnlyWhereSomethingMoves() {
    let wide = CGRect(x: 0, y: 0, width: 300, height: 100)
    let shown = [WindowOrder.Window(number: 9, pid: agentsApp, bounds: right)]
    #expect(order((1, 1, left), (2, 2, wide)).placesDisturbed(by: shown, front: 1) == [right])
    // Window 3 is raised after window 2, which shows over it until then, and not over the rest.
    let small = CGRect(x: 210, y: 0, width: 20, height: 100)
    #expect(order((1, 1, left), (3, 3, small), (2, 2, wide)).placesDisturbed(by: shown, front: 1) == [right, small])
    // Two side by side, of which the app covers only the edges, do not stand still as a whole.
    let west = CGRect(x: 100, y: 0, width: 150, height: 100), east = CGRect(x: 250, y: 0, width: 900, height: 100)
    #expect(order((1, 1, left), (2, 2, west), (3, 3, east)).placesDisturbed(by: shown, front: 1) == [right])
    #expect(order((1, 1, left)).placesDisturbed(by: [], front: 1) == [])
  }

  // A click there would go to a window the user cannot see.
  @Test func nothingIsCoveredUnderThePointer() {
    let display = CGRect(x: 0, y: 0, width: 1000, height: 800), second = CGRect(x: 1000, y: 0, width: 1000, height: 800)
    let place = CGRect(x: 200, y: 200, width: 100, height: 100), away = CGPoint(x: 900, y: 700)
    func parts(_ place: CGRect, front: [CGRect] = [], pointer: CGPoint) -> [CGRect]? { partsToCover([place], on: [display, second], front: front, pointer: pointer) }
    #expect(parts(place, pointer: away) == [CGRect(x: 140, y: 140, width: 220, height: 220)])
    #expect(parts(place, pointer: CGPoint(x: 250, y: 250)) == nil)
    // Over the window in front a click goes to that one.
    #expect(parts(place, front: [CGRect(x: 240, y: 0, width: 760, height: 800)], pointer: CGPoint(x: 250, y: 250))?.count == 1)
    #expect(parts(place, front: [display], pointer: away) == [])
    // On two displays, a part on each.
    #expect(parts(CGRect(x: 900, y: 200, width: 200, height: 100), pointer: .zero)
      == [CGRect(x: 840, y: 140, width: 160, height: 220), CGRect(x: 1000, y: 140, width: 160, height: 220)])
  }

  // An app that slides its window to a new place was taken for the user moving it, so the window stayed where it was put.
  @Test func aWindowOnItsWayIsNotMovedByTheUser() {
    let origin = CGPoint(x: 1320, y: 406), place = CGPoint(x: 3040, y: 1124)
    for point in [origin, place, CGPoint(x: 1538, y: 497), CGPoint(x: 2033, y: 704), CGPoint(x: 3039, y: 1124)] {
      #expect(isOnTheWay(point, from: origin, to: [place]))
    }
    #expect(!isOnTheWay(CGPoint(x: 2033, y: 760), from: origin, to: [place]))
    #expect(!isOnTheWay(CGPoint(x: 3200, y: 1190), from: origin, to: [place]))
    // Where macOS put it instead of the place asked for.
    #expect(isOnTheWay(CGPoint(x: 1300, y: 900), from: origin, to: [place, CGPoint(x: 1300, y: 900)]))
    #expect(!isOnTheWay(CGPoint(x: 5, y: 5), from: .zero, to: [.zero]))
  }

  @Test func nothingIsRaisedWhenTheUserSeesTheSame() {
    let same = order((1, 1, left), (9, 9, left))
    #expect(raised(same, same) == [])
    // The app was above that window before, or covers nothing.
    #expect(raised(order((9, 9, left), (1, 1, left)), order((9, 9, left), (1, 1, left))) == [])
    #expect(raised(order((1, 1, left), (9, 9, right)), order((9, 9, right), (1, 1, left))) == [])
  }

  @Test func windowsKeepTheirOwnOrder() {
    // 1 lay over a part of 2, so raising 2 alone would cover it. From back to front.
    let part = CGRect(x: 0, y: 0, width: 50, height: 100)
    let before = order((1, 1, part), (2, 2, left), (3, 3, right), (9, 9, left))
    #expect(raised(before, order((1, 1, part), (9, 9, left), (2, 2, left), (3, 3, right))) == [2, 1])
  }

  // macOS puts a raised window right below those of the app with the focus, so it stays covered while the agent's app is
  // above that one too, wherever on the screen it is.
  @Test func theFocusedAppsWindowGoesFirstWhereTheAppCameOverIt() {
    func raised(_ before: WindowOrder, _ after: WindowOrder) -> [CGWindowID] { before.toRaise(over: agentsApp, in: after, front: 1).map(\.number) }
    let before = order((1, 1, right), (2, 2, left), (9, 9, left))
    #expect(raised(before, order((9, 9, left), (1, 1, right), (2, 2, left))) == [1, 2])
    #expect(raised(before, order((1, 1, right), (9, 9, left), (2, 2, left))) == [2])
    // Covering nothing, it is left alone.
    #expect(raised(order((1, 1, right), (9, 9, left)), order((9, 9, left), (1, 1, right))) == [])
    #expect(raised(order((1, 1, left), (9, 9, left)), order((9, 9, left), (1, 1, left))) == [1])
  }

  // Raised, it would show in full for a moment, as a large one behind three others did at each dialog.
  @Test func aWindowTheUserDidNotSeeIsNotRaised() {
    let before = order((1, 1, right), (2, 2, left), (3, 3, left.union(right)), (9, 9, left))
    #expect(raised(before, order((1, 1, right), (10, 9, left), (9, 9, left), (2, 2, left), (3, 3, left.union(right)))) == [2])
    // Of nothing visible, nothing.
    #expect(raised(before, order((1, 1, right), (2, 2, left), (10, 9, left), (9, 9, left), (3, 3, left.union(right)))) == [])
  }

  @Test func whatWasSeenShowsAgainFromAnyOrder() {
    var random = SystemRandomNumberGenerator()
    for _ in 0..<300 {
      let before = WindowOrder(windows: (1...7).map { number in
        let box = CGRect(x: Int.random(in: 0...6, using: &random) * 10, y: Int.random(in: 0...6, using: &random) * 10, width: Int.random(in: 1...6, using: &random) * 10, height: Int.random(in: 1...6, using: &random) * 10)
        return WindowOrder.Window(number: CGWindowID(number), pid: number == 7 ? agentsApp : pid_t(number), bounds: box)
      })
      let dialog = WindowOrder.Window(number: 10, pid: agentsApp, bounds: CGRect(x: 20, y: 20, width: 40, height: 40))
      let now = WindowOrder(windows: [dialog, before.windows[6]] + before.windows.dropLast())
      let after = now.raising(before.toRaise(over: agentsApp, in: now, front: 1), front: 1)
      for x in 0..<12 { for y in 0..<12 {
        let point = CGPoint(x: x * 10 + 5, y: y * 10 + 5)
        let seen = before.windows.first { $0.bounds.contains(point) }, shown = after.windows.first { $0.bounds.contains(point) }
        if let seen, seen.pid != agentsApp { #expect(shown == seen, "\(point) \(numbers(before)) \(numbers(after))") }
      } }
    }
  }

  @Test func aWindowTheUserClosedMeanwhileIsLeftOut() {
    #expect(raised(order((1, 1, left), (2, 2, left), (9, 9, left)), order((9, 9, left), (2, 2, left))) == [2])
  }

  private func numbers(_ order: WindowOrder) -> [CGWindowID] { order.windows.map(\.number) }

  // A sheet on a window that was over another one already hides nothing more of it.
  @Test func aDialogWithinTheAppsOwnWindowCoversNothingNew() {
    let before = order((9, 9, left), (1, 1, left), (2, 2, left))
    #expect(raised(before, order((10, 9, left.insetBy(dx: 20, dy: 20)), (9, 9, left), (1, 1, left), (2, 2, left))) == [])
    let half = CGRect(x: 0, y: 0, width: 50, height: 100)
    #expect(raised(order((9, 9, half), (1, 1, left), (2, 2, left)), order((10, 9, left), (9, 9, half), (1, 1, left), (2, 2, left))) == [1])
  }

  @Test func whatTheUserRearrangesMeanwhileStays() {
    let before = order((1, 1, left), (2, 2, left), (9, 9, left), (3, 3, left))
    // They went to 3 and opened 4.
    let now = order((9, 9, left), (4, 4, left), (3, 3, left), (1, 1, left), (2, 2, left))
    #expect(numbers(before.adopting(now, apartFrom: agentsApp)) == [4, 3, 1, 2, 9])
    #expect(numbers(before.adding(now, apartFrom: agentsApp)) == [1, 2, 9, 4, 3])
  }

  // On another display they brought up a window the app's was in front of, and then the app came over the others.
  @Test func aWindowTheUserBringsUpDoesNotTakeTheAppsAlong() {
    let before = order((1, 1, left), (2, 2, left), (9, 9, left), (3, 3, right), (4, 4, left))
    let kept = before.adopting(order((3, 3, right), (1, 1, left), (2, 2, left), (9, 9, left), (4, 4, left)), apartFrom: agentsApp)
    #expect(numbers(kept) == [3, 1, 2, 9, 4])
    #expect(raised(kept, order((3, 3, right), (9, 9, left), (1, 1, left), (2, 2, left), (4, 4, left))) == [1])
    // They left the app itself for the last one.
    #expect(numbers(order((9, 9, left), (1, 1, left), (3, 3, left)).adopting(order((3, 3, left), (1, 1, left)), apartFrom: agentsApp)) == [3, 9, 1])
  }

  @Test func theFocusGoesBackAtOnceToTheAppTheUserWasInLast() {
    var keeper = FocusKeeper(app: agentsApp, users: 1)
    #expect(keeper.appToReturnTo(front: 1) { false } == nil)
    #expect(keeper.appToReturnTo(front: agentsApp) { false } == 1)
    // They went on to another app meanwhile.
    #expect(keeper.appToReturnTo(front: 2) { false } == nil)
    #expect(keeper.appToReturnTo(front: agentsApp) { false } == 2)
  }

  @Test func aUserWhoWentToTheAppIsNotSentBackMeanwhile() {
    var keeper = FocusKeeper(app: agentsApp, users: 1)
    #expect(keeper.appToReturnTo(front: agentsApp) { true } == nil)
    // Asked as the app comes forward, not again later.
    #expect(keeper.appToReturnTo(front: agentsApp) { false } == nil)
    // They were in it from the start.
    var own = FocusKeeper(app: agentsApp, users: agentsApp)
    #expect(own.appToReturnTo(front: agentsApp) { false } == nil)
  }

  @Test func anAppThatInsistsIsNotFoughtForever() {
    var keeper = FocusKeeper(app: agentsApp, users: 1)
    let returns = (0..<50).compactMap { _ in keeper.appToReturnTo(front: agentsApp) { false } }
    #expect(returns.count == 5)
  }

  // Backstage's own window can be the covered one. Requests run on threads of their own, and macOS 27.3 ends an app that
  // orders a window from one of those.
  @Test func theAppsOwnWindowIsRaisedOnTheMainThread() async throws {
    let number = await MainActor.run { () -> Int in
      _ = NSApplication.shared.setActivationPolicy(.prohibited)
      let window = RaisedWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.alphaValue = 0
      window.orderBack(nil)
      return window.windowNumber
    }
    let target = WindowOrder.Window(number: CGWindowID(number), pid: getpid(), bounds: .zero)
    await withCheckedContinuation { done in
      Thread.detachNewThread {
        UsersView.raise([target], front: nil)
        done.resume()
      }
    }
    #expect(RaisedWindow.onMainThread.withLock { $0 } == [true])
    await MainActor.run { NSApplication.shared.window(withWindowNumber: number)?.close() }
  }
}

private final class RaisedWindow: NSWindow {
  // For each time it was brought up, whether that was on the main thread.
  nonisolated static let onMainThread = Mutex<[Bool]>([])
  override func orderFrontRegardless() {
    Self.onMainThread.withLock { $0.append(Thread.isMainThread) }
    super.orderFrontRegardless()
  }
}

// Chromium is blank while hidden, so its apps are the ones that start behind the user's windows instead.
@Test(arguments: [("Electron Framework.framework", false), ("Google Chrome Framework.framework/Versions/Current/Helpers", false), ("Sparkle.framework", true)])
func onlyChromiumAppsStartShown(framework: String, isHidden: Bool) throws {
  let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
  try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Frameworks/" + framework), withIntermediateDirectories: true)
  // A folder left behind only takes space.
  defer { try? FileManager.default.removeItem(at: app) }
  #expect(startsHidden(path: app.path) == isHidden)
}
