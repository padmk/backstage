import AppKit
import ApplicationServices
import HelperLink

// An app lists only the windows of the Spaces on show, unless it is hidden. Those on the user's other Spaces
// answer like any other once there is an element for them, and one can be made from the app's own number
// for it. The numbers are small and given out in order, so they are tried one after another.

private typealias ElementWithToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
private typealias DisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
private typealias WindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

private let elementWithToken = lookUp("_AXUIElementCreateWithRemoteToken", as: ElementWithToken.self, in: dlopen(nil, RTLD_NOW))
private let displaySpaces = lookUp("SLSCopyManagedDisplaySpaces", as: DisplaySpaces.self, in: skyLight)
private let windowSpaces = lookUp("SLSCopySpacesForWindows", as: WindowSpaces.self, in: skyLight)

// Every Space a window is on, not only the current ones.
private let allSpaces: Int32 = 0x7
// Marks a token of the Accessibility elements that AppKit makes.
private let tokenKind: Int32 = 0x636f_636f
private let maxElementNumber: UInt64 = 4000
private let searchSeconds = 0.25
// How long an answer holds: looking takes a few milliseconds and the windows of an app are asked for all the time.
private let holdSeconds = 1.0
// One that was not found is not searched for again at once.
private let searchAgainSeconds = 20.0

enum OtherSpaces {
  // Request-scoped server-window inventory and current display Spaces, so list_windows does not re-fetch
  // CGWindowListCopyWindowInfo(.optionAll) and SLSCopyManagedDisplaySpaces once per PID.
  final class Snapshot {
    private let candidatesByPid: [pid_t: [CGWindowID]]
    private var resolvedShown: Set<Int>?

    init(windows: [ServerWindow]) {
      var grouped: [pid_t: [CGWindowID]] = [:]
      for window in windows where !window.onScreen && (window.named || window.frame.height >= 60) {
        grouped[window.pid, default: []].append(window.id)
      }
      candidatesByPid = grouped
    }

    func candidates(for pid: pid_t) -> [CGWindowID] { candidatesByPid[pid] ?? [] }

    func shownSpaces(connection id: Int32) -> Set<Int> {
      if let resolvedShown { return resolvedShown }
      let displays = displaySpaces?(id)?.takeRetainedValue() as? [[String: Any]] ?? []
      let shown = Set(displays.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int })
      resolvedShown = shown
      return shown
    }
  }

  private struct Known {
    var at = -Double.infinity
    var windows: [(number: CGWindowID, element: AXUIElement)] = []
    var missing: [CGWindowID: Double] = [:]
  }

  private static let known = Exclusive<[pid_t: Known]>([:])

  static var areReachable: Bool { elementWithToken != nil && mainConnection != nil && displaySpaces != nil && windowSpaces != nil }

  // The app's windows on Spaces that are not on show, front to back as the window server has them.
  static func windows(of application: AXUIElement, besides listed: [AXUIElement], snapshot: Snapshot? = nil) -> [AXUIElement] {
    guard elementWithToken != nil, !isScreenLocked() else { return [] }
    var pid = pid_t(0)
    guard AXUIElementGetPid(application, &pid) == .success else { return [] }
    let now = ProcessInfo.processInfo.systemUptime
    var mine = known.withLock { $0[pid] } ?? Known()
    if now - mine.at > holdSeconds {
      let wanted = numbers(of: pid, snapshot: snapshot)
      mine.windows = wanted.compactMap { number in mine.windows.first { $0.number == number && windowNumber(of: $0.element) == number } }
      mine.missing = mine.missing.filter { now - $0.value < searchAgainSeconds }
      let listedNumbers = wanted.isEmpty ? [] : Set(listed.compactMap(windowNumber(of:)))
      let unknown = Set(wanted).subtracting(mine.windows.map(\.number)).subtracting(mine.missing.keys).subtracting(listedNumbers)
      if !unknown.isEmpty {
        let found = search(pid, for: unknown)
        for number in unknown where found[number] == nil { mine.missing[number] = now }
        mine.windows = wanted.compactMap { number in
          mine.windows.first { $0.number == number } ?? found[number].map { (number, $0) }
        }
      }
      mine.at = now
      known.withLock { all in
        all[pid] = mine
        all = all.filter { now - $0.value.at < 600 }
      }
    }
    guard !mine.windows.isEmpty else { return [] }
    let listedNumbers = Set(listed.compactMap(windowNumber(of:)))
    return mine.windows.filter { !listedNumbers.contains($0.number) && windowNumber(of: $0.element) == $0.number }.map(\.element)
  }

  // Whether a window on another Space was not reached when last looked for. One without a name is only a helper of the app's,
  // but macOS tells names only with the permission to record the screen.
  static func missesWindow(of pid: pid_t) -> Bool {
    let missing = Set(known.withLock { $0[pid] }?.missing.keys.map { $0 } ?? [])
    guard !missing.isEmpty else { return false }
    let tellsNames = permissionState(.screenRecording) == .granted
    return serverWindows().contains { ($0.named || !tellsNames) && missing.contains($0.id) }
  }

  // Windows that are on some Space, but on none that a display shows now. A window that was closed or put away is on none.
  private static func numbers(of pid: pid_t, snapshot: Snapshot? = nil) -> [CGWindowID] {
    let candidates = snapshot?.candidates(for: pid) ?? serverWindows().filter { $0.pid == pid && !$0.onScreen && ($0.named || $0.frame.height >= 60) }.map(\.id)
    return elsewhere(candidates, snapshot: snapshot)
  }

  static func isElsewhere(_ number: CGWindowID) -> Bool { !elsewhere([number]).isEmpty }

  private static func elsewhere(_ candidates: [CGWindowID], snapshot: Snapshot? = nil) -> [CGWindowID] {
    guard !candidates.isEmpty, let mainConnection, let displaySpaces, let windowSpaces else { return [] }
    let id = mainConnection()
    let shown: Set<Int>
    if let snapshot {
      shown = snapshot.shownSpaces(connection: id)
    } else {
      let displays = displaySpaces(id)?.takeRetainedValue() as? [[String: Any]] ?? []
      shown = Set(displays.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int })
    }
    guard !shown.isEmpty else { return [] }
    return candidates.filter { number in
      let spaces = windowSpaces(id, allSpaces, [Int(number)] as CFArray)?.takeRetainedValue() as? [Int] ?? []
      return !spaces.isEmpty && shown.isDisjoint(with: spaces)
    }
  }

  // Nil when macOS does not say.
  static func isOnSpace(_ number: CGWindowID) -> Bool? {
    guard let mainConnection, let windowSpaces, let spaces = windowSpaces(mainConnection(), allSpaces, [Int(number)] as CFArray)?.takeRetainedValue() as? [Int] else { return nil }
    return !spaces.isEmpty
  }

  private static func search(_ pid: pid_t, for wanted: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
    guard let elementWithToken else { return [:] }
    let end = ProcessInfo.processInfo.systemUptime + searchSeconds
    var found: [CGWindowID: AXUIElement] = [:]
    for number in 0..<maxElementNumber where found.count < wanted.count {
      guard ProcessInfo.processInfo.systemUptime < end else { break }
      guard let element = elementWithToken(token(pid: pid, number: number) as CFData)?.takeRetainedValue() else { continue }
      AXUIElementSetMessagingTimeout(element, Float(searchSeconds))
      guard stringAttribute(element, kAXRoleAttribute) == kAXWindowRole, let window = windowNumber(of: element), wanted.contains(window) else { continue }
      AXUIElementSetMessagingTimeout(element, 0)
      found[window] = element
    }
    return found
  }

  static func token(pid: pid_t, number: UInt64) -> Data {
    var data = Data()
    withUnsafeBytes(of: pid) { data.append(contentsOf: $0) }
    withUnsafeBytes(of: Int32(0)) { data.append(contentsOf: $0) }
    withUnsafeBytes(of: tokenKind) { data.append(contentsOf: $0) }
    withUnsafeBytes(of: number) { data.append(contentsOf: $0) }
    return data
  }
}
