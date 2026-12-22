// The files operations are given, shared by every app that takes a path. macOS itself guards other apps' data and
// folders such as Documents.

import Foundation
import HelperLink

// The home folder as the file system names it, for checks of resolved paths.
let resolvedHome = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path

// Resolves links in the deepest folder that exists, since resolving skips a path that does not exist and a
// missing folder under /Volumes could otherwise hide a link to the system disk.
private func resolvingExistingFolders(_ url: URL) -> URL {
  var existing = url
  var rest: [String] = []
  while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
    rest.insert(existing.lastPathComponent, at: 0)
    existing.deleteLastPathComponent()
  }
  return rest.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
}

// Whether `inner` lies in `outer` or is it, by what the file system says each folder is: one folder can go by several
// names, through a link, other letter case or /System/Volumes/Data. `outer` itself may be a link, which then counts.
func holds(_ outer: String, _ inner: String) -> Bool {
  func identity(_ path: String) -> [UInt64]? {
    var status = stat()
    return lstat(path, &status) == 0 ? [UInt64(bitPattern: Int64(status.st_dev)), UInt64(status.st_ino)] : nil
  }
  guard let wanted = identity(outer) else { return false }
  return [URL(fileURLWithPath: inner), resolvingExistingFolders(URL(fileURLWithPath: inner))].contains { url in
    var url = url
    while true {
      if identity(url.path) == wanted { return true }
      if url.path == "/" { return false }
      url.deleteLastPathComponent()
    }
  }
}

// Backstage's own files hold the user's exclusions and agreement, which change only in the window. `orAround` is for what
// takes everything in a folder with it, such as moving it to the Trash.
func requireNotOwnFile(_ path: String, orAround: Bool = false, directories: Directories = Configuration.directories) throws {
  let own = [directories.config, directories.data, directories.state]
  guard own.contains(where: { holds(resolvingExistingFolders(URL(fileURLWithPath: $0)).path, path) || (orAround && holds(path, $0)) }) else { return }
  throw HelperError(code: "not_allowed", message: "\(path) holds Backstage's own files, which only the user changes, in the Backstage window.")
}

// The folder macOS guards as a whole that holds a path, such as Documents, iCloud Drive or a volume, to name it
// when macOS keeps the helper out.
private func guardedFolder(of path: String, home: String) -> String {
  guard let base = [home, "/Volumes"].first(where: { path.hasPrefix($0 + "/") }) else { return (path as NSString).deletingLastPathComponent }
  let depth = path.hasPrefix(home + "/Library/") ? 2 : 1
  let parts = path.dropFirst(base.count).split(separator: "/").prefix(depth)
  return ([base] + parts.map(String.init)).joined(separator: "/")
}

// Whether something exists at a path, without following a final link. A path macOS keeps from the helper, such as
// a file in Documents before the user allows it, fails with permission_missing rather than passing for missing.
func entryExists(_ path: String, home: String = resolvedHome) throws -> Bool {
  var status = stat()
  guard lstat(path, &status) != 0 else { return true }
  guard [EPERM, EACCES].contains(errno) else { return false }
  let folder = guardedFolder(of: path, home: home)
  throw HelperError(code: "permission_missing", message: "macOS does not let Backstage reach \(folder). Ask the user to allow Backstage access to it in System Settings > Privacy & Security > Files and Folders, then try again.")
}

// The file a path argument names. With followingLink, a link is resolved, for operations that open what it points to;
// otherwise the link itself is acted on, so only its folder is resolved.
func userPath(_ arguments: JSON, key: String = "path", mustExist: Bool = true, followingLink: Bool = false, home: String = resolvedHome) throws -> URL {
  let text = try string(arguments, key)
  let expanded = (text as NSString).expandingTildeInPath
  guard expanded.hasPrefix("/") else { throw HelperError(code: "invalid_arguments", message: "\(key) must be absolute or start with ~.") }
  let given = URL(fileURLWithPath: expanded).standardizedFileURL
  let url = followingLink
    ? resolvingExistingFolders(given)
    : resolvingExistingFolders(given.deletingLastPathComponent()).appendingPathComponent(given.lastPathComponent)
  try requireNotOwnFile(url.path)
  if mustExist, try !entryExists(url.path, home: home) { throw HelperError(code: "not_found", message: "\(url.path) does not exist.") }
  return url
}

// The kinds of copies Backstage hands agents, each under a folder of its own in the system's temporary folder.
enum CopyFolder: String, CaseIterable {
  case audioRecordings = "audio-recordings", messagesAttachments = "messages-attachments"
  case whatsAppMedia = "whatsapp-media", photosExport = "photos-export"
}

// A new private folder for one copy an operation hands the agent, such as an attachment it cannot read where the app
// keeps it: under the system's temporary folder, readable only by the user, so nothing is replaced and no other copy
// is reached through it. macOS clears the temporary folder over time.
func newCopyFolder(_ kind: CopyFolder) throws -> URL {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(kind.rawValue, isDirectory: true)
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  } catch {
    throw HelperError(code: "action_failed", message: "No folder for the copy could be made: \(error.localizedDescription)")
  }
  return folder
}

// An attachment larger than this is not copied: an agent has no use for it, and it would fill the disk. The same
// bound as a Photos export.
let maxCopiedBytes: Int64 = 4 << 30

// Copies one regular file an app keeps out of others' reach into a new private copy folder, and returns the copy. A
// folder, a link or another kind of entry, and a file over maxCopiedBytes, are refused; a copy that fails leaves no
// folder behind. `what` names the file in messages.
func copyOut(_ source: URL, to kind: CopyFolder, what: String) throws -> URL {
  // A file whose type or size cannot be read is refused like any file that is not a regular one.
  // try?: an unreadable entry is reported by the guard below.
  let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
  guard values?.isRegularFile == true, values?.isSymbolicLink != true, let size = values?.fileSize else {
    throw HelperError(code: "not_found", message: "\(what) is not a file on this Mac.")
  }
  guard Int64(size) <= maxCopiedBytes else {
    throw HelperError(code: "action_failed", message: "\(what) is larger than \(maxCopiedBytes >> 30) GB, so it was not copied.")
  }
  // A request stopped while the database and the file were read copies nothing.
  try currentConnection()?.throwIfStopped()
  let folder = try newCopyFolder(kind)
  let destination = folder.appendingPathComponent(source.lastPathComponent)
  do {
    try FileManager.default.copyItem(at: source, to: destination)
  } catch {
    // A folder left behind on failure holds no result and only takes space.
    try? FileManager.default.removeItem(at: folder)
    throw HelperError(code: "action_failed", message: "\(what) could not be copied: \(error.localizedDescription)")
  }
  return destination
}

// A file an app is handed to open, with links resolved.
func openableFile(_ text: String, home: String = resolvedHome) throws -> URL {
  let expanded = (text as NSString).expandingTildeInPath
  guard expanded.hasPrefix("/") else { throw HelperError(code: "invalid_arguments", message: "Each file must be absolute or start with ~.") }
  let url = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
  var isFolder: ObjCBool = false
  guard try entryExists(url.path, home: home), FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
    throw HelperError(code: "not_found", message: "\(text) is not a file.")
  }
  return url
}
