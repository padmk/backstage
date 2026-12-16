// Finder for what a shell cannot see: what the user has selected, the folder in front, revealing a file, tags,
// and moving to the Trash in a way the user can put back. Other file work belongs to the shell.

import Foundation

private let target = "Finder"

private func paths(_ urls: Any) -> [String] {
  (urls as? [String] ?? []).compactMap { URL(string: $0)?.path }
}

// Only paths in the reachable set; the others are counted, not named.
private func reported(_ all: [String]) -> JSON {
  let shown = all.compactMap(reportablePath)
  var result: JSON = ["paths": shown]
  if shown.count < all.count { result["outside_reach"] = all.count - shown.count }
  return result
}

private let selection = Operation(name: "selection", summary: "List the files selected in the front Finder window", effect: .reads, arguments: []) { _ in
  let urls = try runScript("return Application('Finder').selection().map((item) => item.url());", target: target)
  return reported(paths(urls))
}

private let frontFolder = Operation(name: "front_folder", summary: "The folder shown in the front Finder window, or the Desktop", effect: .reads, arguments: []) { _ in
  let url = try runScript("return Application('Finder').insertionLocation().url();", target: target)
  let folder = paths([url]).first ?? ""
  guard let shown = reportablePath(folder) else { return ["path": "", "outside_reach": true] }
  return ["path": shown]
}

private let reveal = Operation(
  name: "reveal", summary: "Show a file selected in a Finder window, behind the app you are in", effect: .changes,
  arguments: [Argument(name: "path", kind: .string, required: true, description: "Absolute path, or one starting with ~")]
) { arguments in
  let url = try userPath(arguments)
  let urls = try runScript("const Finder = Application('Finder'); changeBegins({ path: args.path }); Finder.reveal(Path(args.path)); delay(0.3); return Finder.selection().map((item) => item.url());",
                           arguments: ["path": url.path], target: target)
  return ["path": url.path, "verified": paths(urls).contains { URL(fileURLWithPath: $0).standardizedFileURL.path == url.path }]
}

// Tags are set on what a link leads to, not on the link: observed on macOS 27.2.1, setResourceValue with tagNamesKey
// on a symbolic link wrote the tags to its target and left the link without any. So a link is checked by its target.
private let getTags = Operation(
  name: "get_tags", summary: "Read a file's Finder tags", effect: .reads,
  arguments: [Argument(name: "path", kind: .string, required: true, description: "Absolute path, or one starting with ~")]
) { arguments in
  let url = try userPath(arguments, followingLink: true)
  return ["path": url.path, "tags": try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []]
}

private let setTags = Operation(
  name: "set_tags", summary: "Replace a file's Finder tags", effect: .changes,
  arguments: [
    Argument(name: "path", kind: .string, required: true, description: "Absolute path, or one starting with ~"),
    Argument(name: "tags", kind: .string, required: true, description: "Tag names separated by commas; empty removes every tag"),
  ]
) { arguments in
  let url = try userPath(arguments, followingLink: true)
  let tags = try string(arguments, "tags").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  try beginEffect()
  try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
  var fresh = url
  fresh.removeAllCachedResourceValues()
  let saved = try fresh.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
  return ["path": url.path, "tags": saved, "verified": saved == tags]
}

private let trash = Operation(
  name: "trash", summary: "Move a file or folder to the Trash, where the user can put it back", effect: .changes,
  arguments: [Argument(name: "path", kind: .string, required: true, description: "Absolute path, or one starting with ~")]
) { arguments in
  let url = try userPath(arguments)
  // Finder asks for an administrator password to trash a symbolic link and then fails, so a link goes to the
  // Trash directly. Everything else goes through Finder, which records where it came from for Put Back.
  let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
  var trashed: Any = ""
  if isLink {
    var location: NSURL?
    try beginEffect()
    try FileManager.default.trashItem(at: url, resultingItemURL: &location)
    trashed = location?.absoluteString ?? ""
  } else {
    trashed = try runScript("changeBegins({ path: args.path }); return Application('Finder').delete(Path(args.path)).url();", arguments: ["path": url.path], target: target)
  }
  // Gone only when the file system says there is no such item; an item it cannot look at may still be there.
  var status = stat()
  let gone = lstat(url.path, &status) != 0 && errno == ENOENT
  var result: JSON = ["path": url.path, "verified": gone]
  if let location = paths([trashed]).first { result["trashed_as"] = location }
  return result
}

let finderKnowledge = AppKnowledge(
  bundleId: "com.apple.finder", name: "Finder", scripted: true,
  usesScripting: { $0 != "get_tags" && $0 != "set_tags" },
  summary: "Read the selection and front folder, reveal files, set tags, move to the Trash",
  access: "Reach your files through Finder",
  pitfalls: [
    "For reading, copying or moving files, use a shell; these operations cover what only Finder knows.",
    "Only files in the home folder or on external volumes are reachable.",
    "reveal opens a Finder window if none shows the file; it stays behind the app you are in.",
  ],
  operations: [selection, frontFolder, reveal, getTags, setTags, trash])
