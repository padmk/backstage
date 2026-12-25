// Whether the user knows that agents may use every app. Through 0.6 agents could use only the apps on a list the
// user kept, approvals.json. Someone who updates with such a list confirms the change once in the window; until then
// that list still decides, so access never grows unseen. A new user has neither file, and starts with every app.

import Foundation

public enum OpenAccess {
  public static let confirmedKey = "everyAppConfirmed"
  // The switch in 0.6 that allowed every app. Whoever had it on goes on with every app, and is still asked, since the
  // other Macs and windows on a locked screen are new to them.
  public static let earlierSwitchKey = "allowsEveryApp"

  private static func object(at path: String) -> [String: Any]? {
    // A file that is missing or cannot be read holds no confirmation and no list.
    FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
  }

  public static func isConfirmed(in directories: Directories) -> Bool {
    if object(at: directories.settingsPath)?[confirmedKey] as? Bool == true { return true }
    let manager = FileManager.default
    return !manager.fileExists(atPath: directories.settingsPath) && !manager.fileExists(atPath: directories.approvalsPath)
  }

  // Whether an app may be used before the answer: it was allowed before.
  public static func wasAllowed(_ bundleId: String, in directories: Directories) -> Bool {
    object(at: directories.settingsPath)?[earlierSwitchKey] as? Bool == true || earlierApps(in: directories).contains(bundleId)
  }

  // The bundle ids on the list from before. One allowed for a while is on it only until then, and each entry is read on
  // its own, so a broken one hides no other.
  public static func earlierApps(in directories: Directories) -> Set<String> {
    let entries = (object(at: directories.approvalsPath)?["approvals"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    let iso = Date.ISO8601FormatStyle()
    return Set(entries.filter { entry in
      guard let expiry = entry["expires_at"] else { return true }
      // An unparseable expiry date fails closed so the entry is treated as expired.
      return (expiry as? String).flatMap { try? iso.parse($0) }.map { $0 > Date() } ?? false
    }.compactMap { $0["bundle_id"] as? String })
  }

  // The other Macs agents could reach before, by the name ssh reaches each under.
  public static func earlierComputers(in directories: Directories) -> [String] {
    object(at: directories.settingsPath)?["allowedComputers"] as? [String] ?? []
  }

  // Why another Mac cannot be used yet, or nil.
  public static func refusal(of computer: String, in directories: Directories) -> String? {
    if isConfirmed(in: directories) || earlierComputers(in: directories).contains(computer) { return nil }
    return "not_confirmed: Since an update agents may use every app and the user's other Macs, and the user has not confirmed that yet. Ask them to open \(Product.appName) and answer the question in its window."
  }
}
