// How a path given to an operation is resolved, on a home folder made in a temporary folder.

@testable import App
import Foundation
import Testing

// A home with a Library holding app data and iCloud Drive, a document, and links out of it and into Library.
private final class Home {
  let folder: TemporaryFolder
  let path: String

  init() throws {
    folder = try TemporaryFolder()
    path = folder.path + "/Home"
    try folder.file("Home/Library/Messages/chat.db")
    try folder.file("Home/Library/Mobile Documents/com~apple~CloudDocs/notes.txt")
    try folder.file("Home/Documents/report.txt")
    try folder.folder("Home/Documents/Folder")
    try folder.link("Home/ToEtc", to: "/etc")
    try folder.link("Home/ToHosts", to: "/etc/hosts")
    try folder.link("Home/ToLibrary", to: path + "/Library")
  }

  func user(_ relative: String, mustExist: Bool = true, followingLink: Bool = false) throws -> URL {
    try userPath(["path": path + relative], mustExist: mustExist, followingLink: followingLink, home: path)
  }
}

@Suite struct PathTests {
  @Test func filesAreReachableUnderTheirOwnNames() throws {
    let home = try Home()
    for relative in ["/Documents/report.txt", "/Library/Messages/chat.db", "/Library/Mobile Documents/com~apple~CloudDocs/notes.txt"] {
      #expect(try home.user(relative).path == home.path + relative)
      #expect(try openableFile(home.path + relative, home: home.path).path == home.path + relative)
    }
    #expect(try home.user("/Documents/new.pdf", mustExist: false).path == home.path + "/Documents/new.pdf")
    helperError("not_found") { try home.user("/Documents/missing.txt") }
    helperError("not_found") { try openableFile(home.path + "/Documents/missing.txt", home: home.path) }
    helperError("invalid_arguments") { try userPath(["path": "Documents/report.txt"], home: home.path) }
    // An editor opens a project folder.
    #expect(try openableFile(home.path + "/Documents/Folder", home: home.path).path == home.path + "/Documents/Folder")
  }

  @Test func aLinkIsActedOnItselfUnlessFollowed() throws {
    let home = try Home()
    #expect(try home.user("/ToLibrary").path == home.path + "/ToLibrary")
    #expect(try home.user("/ToLibrary", followingLink: true).path == home.path + "/Library")
    #expect(try home.user("/ToLibrary/Messages/chat.db").path == home.path + "/Library/Messages/chat.db")
  }

  @Test func aFolderTheHelperMayNotReadIsReportedAsAMissingPermission() throws {
    let home = try Home()
    try home.folder.file("Home/Locked/inner/secret.txt")
    let locked = home.path + "/Locked"
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
    // Restoring the permissions only lets the temporary folder be removed.
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
    let error = helperError("permission_missing") { try home.user("/Locked/inner/secret.txt") }
    #expect(error?.message.contains(locked + ".") == true)
    helperError("permission_missing") { try openableFile(locked + "/inner/secret.txt", home: home.path) }
  }

  // Pages and Numbers report a document's file as the app gives it; a place the app did not give is refused rather
  // than taken for a document without a file.
  @Test func anOpenDocumentNeedsAPlaceTheAppGave() throws {
    #expect(try documentPath("/Users/someone/report.pages") == "/Users/someone/report.pages")
    #expect(try documentPath("") == "")
    helperError("action_failed") { try documentPath(nil) }
    helperError("action_failed") { try documentPath(NSNull()) }
  }
}
