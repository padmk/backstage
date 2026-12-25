// The settings people change in the Backstage window, in settings.json.

import Foundation
import HelperLink

enum Preferences {
  private static let menuBarKey = "showsMenuBarItem"
  private static let excludedKey = "excludedApps"
  private static let tabKey = "controlTab"
  private static let lockedWindowsKey = "worksInWindowsWhileLocked"
  private static let awayKey = "usesScreenWhenAway"
  private static let askedAppDataKey = "askedAppData"

  private static let lock = NSLock()
  private static var path: String { Configuration.directories.settingsPath }

  // Read on every use, so an edit to the file applies to the next request as the switches in the window do.
  private static func read() -> JSON {
    guard let data = FileManager.default.contents(atPath: path),
      // Unreadable settings are the defaults, as on a first start; the next change writes them anew.
      let settings = try? JSONSerialization.jsonObject(with: data) as? JSON else { return [:] }
    return settings
  }

  private static func value<T>(_ key: String) -> T? { lock.withLock { read()[key] as? T } }

  private static func set(_ key: String, _ value: Any) {
    lock.withLock {
      var settings = read()
      // A file that cannot be read may still hold the apps the user excluded, so it is kept beside the new one.
      if settings.isEmpty, FileManager.default.fileExists(atPath: path) { keepUnreadableFile() }
      settings[key] = value
      do {
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try writePrivateFile(data, to: path)
      } catch {
        // The window reads the settings again, so the switch shows the value that stayed.
        appLog.error("The setting \(key, privacy: .public) could not be saved: \(String(describing: error), privacy: .public)")
      }
    }
  }

  private static func keepUnreadableFile() {
    // try?: whether it can be read is the question.
    guard let data = FileManager.default.contents(atPath: path), (try? JSONSerialization.jsonObject(with: data)) as? JSON == nil else { return }
    do {
      try writePrivateFile(data, to: path + ".unreadable")
    } catch {
      appLog.error("The unreadable settings could not be kept: \(String(describing: error), privacy: .public)")
    }
  }

  // Only the copy in Applications keeps running, shows a menu bar item or starts at login, so test and
  // development copies elsewhere never do.
  static var isInstalledCopy: Bool { Product.appLocations.contains(Bundle.main.bundlePath) }

  static var showsMenuBarItem: Bool {
    get { value(menuBarKey) ?? false }
    set { set(menuBarKey, newValue) }
  }

  // One coherent read of settings.json for authorization decisions, so exclusions and confirmation always come
  // from the same file version and an unreadable or malformed file fails closed.
  enum AccessSettings: Sendable {
    case missing
    case unreadable
    case valid(excluded: Set<String>, isConfirmed: Bool, allowsEveryApp: Bool)
  }

  static func readAccessSettings() -> AccessSettings {
    lock.withLock {
      let url = URL(fileURLWithPath: path)
      let data: Data
      do {
        data = try Data(contentsOf: url)
      } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
        return .missing
      } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
        return .missing
      } catch {
        return .unreadable
      }
      // try?: whether the settings file parses as a JSON object is what determines readability.
      guard let settings = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return .unreadable }
      let excluded: Set<String>
      if let raw = settings[excludedKey] {
        guard let list = raw as? [String] else { return .unreadable }
        excluded = Set(list)
      } else {
        excluded = []
      }
      return .valid(
        excluded: excluded,
        isConfirmed: settings[OpenAccess.confirmedKey] as? Bool == true,
        allowsEveryApp: settings[OpenAccess.earlierSwitchKey] as? Bool == true)
    }
  }

  // The apps the user keeps agents out of, by bundle id, or nil when the file or its list cannot be read, so it is not
  // known which. Told from one read: with two, a file that fails only the second time would exclude none. A missing
  // file excludes none.
  static var exclusions: Set<String>? {
    switch readAccessSettings() {
    case .missing: []
    case .unreadable: nil
    case .valid(let excluded, _, _): excluded
    }
  }

  // The same for the window, which shows and changes them.
  static var excludedApps: Set<String> {
    get { exclusions ?? [] }
    set { set(excludedKey, newValue.sorted()) }
  }

  // See OpenAccess. Recorded when the app starts too, since the settings file it writes for something else would
  // otherwise make a new user look like one from before.
  static func confirmEveryApp() { set(OpenAccess.confirmedKey, true) }

  // Reading windows from their pictures and acting in them while the screen is locked, through private window server
  // calls. On by default, but someone with a list from 0.6 who has not agreed to more yet keeps what they had: off,
  // unless they had switched it on.
  static var worksInWindowsWhileLocked: Bool {
    get { value(lockedWindowsKey) ?? OpenAccess.isConfirmed(in: Configuration.directories) }
    set { set(lockedWindowsKey, newValue) }
  }

  // Agents may bring an app forward while the user is away from the Mac; see screenIsFree. Off by default.
  static var usesScreenWhenAway: Bool {
    get { value(awayKey) ?? false }
    set { set(awayKey, newValue) }
  }

  // The apps whose data macOS has been asked about, by bundle id; see appDataState.
  static var askedAppData: Set<String> {
    get { Set(value(askedAppDataKey) ?? [String]()) }
    set { set(askedAppDataKey, newValue.sorted()) }
  }

  static var lastTab: String? {
    get { value(tabKey) }
    set { set(tabKey, newValue ?? NSNull()) }
  }
  // With either on, the helper stays running instead of stopping when no agent has used it for a while.
  static var keepsRunning: Bool {
    guard isInstalledCopy else { return false }
    if showsMenuBarItem { return true }
    switch LaunchAtLogin.state {
    case .on, .needsApproval: return true
    case .off, .unavailable: return false
    }
  }
}
