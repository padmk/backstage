// Finding an installed app by its bundle id or name, wherever under the folders for apps it is.

import AppKit

// The first four hold nearly every app, so the whole search is made only for one that is not right in them.
private let commonFolders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"]
private let searchedFolders = ["/Applications", NSHomeDirectory() + "/Applications", "/System/Applications", "/System/Library/CoreServices/Applications"]
// Makers put apps into a folder of their own, and some into one for each product in it.
private let folderDepth = 3
private let maxSuggestions = 5

// Only names, never paths, so a request cannot point the helper at a bundle of its choosing.
func installedApp(_ query: String) throws -> URL {
  guard !query.contains("/"), !query.contains("\0") else {
    throw HelperError(code: "invalid_request", message: "Give an app name or bundle id, not a path.")
  }
  let known = onMain { NSWorkspace.shared.urlForApplication(withBundleIdentifier: query) }
    ?? commonFolders.lazy.map { URL(fileURLWithPath: "\($0)/\(query).app") }.first { FileManager.default.fileExists(atPath: $0.path) }
  do {
    return try known ?? searchedApp(query, in: searchedFolders)
  } catch let error as HelperError where error.code == "app_not_found" {
    // People and agents say half a name or what an app is for. Which one is meant is the agent's to tell, not guessed here.
    throw HelperError(code: error.code, message: error.message + " Open now: \(openAppNames().joined(separator: ", ")).")
  }
}

func searchedApp(_ query: String, in folders: [String]) throws -> URL {
  let apps = folders.flatMap { bundles(in: URL(fileURLWithPath: $0), depth: folderDepth) }.map { (url: $0, names: names(of: $0)) }
  let wanted = plain(query)
  let matches = apps.filter { $0.names.contains { plain($0) == wanted } }
  func list(_ apps: [(url: URL, names: [String])]) -> String {
    apps.prefix(maxSuggestions).map { "\($0.names[0]) (\(Bundle(url: $0.url)?.bundleIdentifier ?? $0.url.path))" }.joined(separator: ", ")
  }
  // Two copies of one app are the same to whoever starts it.
  guard Set(matches.map { Bundle(url: $0.url)?.bundleIdentifier ?? $0.url.path }).count < 2 else {
    throw HelperError(code: "ambiguous", message: "\(matches.count) installed apps are called \(query): \(list(matches)). Give the bundle id.")
  }
  if let match = matches.first { return match.url }
  let similar = apps.filter { $0.names.contains { plain($0).contains(wanted) } }
  throw HelperError(code: "app_not_found", message: "\(query) is not installed\(similar.isEmpty ? " under that name. Give its full name or bundle id." : " under that name. Similar: \(list(similar)).")")
}

// What Finder shows it as in the user's language, then its file's name and those it gives itself.
private func names(of app: URL) -> [String] {
  let info = Bundle(url: app)?.infoDictionary
  let shown = FileManager.default.displayName(atPath: app.path)
  return [shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown, app.deletingPathExtension().lastPathComponent]
    + ["CFBundleDisplayName", "CFBundleName"].compactMap { info?[$0] as? String }
}

private func bundles(in folder: URL, depth: Int) -> [URL] {
  // try?: a folder that is not there, or that nobody may look into, has no app to offer.
  let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: .skipsHiddenFiles)) ?? []
  return entries.flatMap { entry -> [URL] in
    if entry.pathExtension.lowercased() == "app" { return [entry] }
    // try?: what does not say that it is a folder is not looked into.
    guard depth > 1, let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]), values.isDirectory == true, values.isPackage != true else { return [] }
    return bundles(in: entry, depth: depth - 1)
  }
}
