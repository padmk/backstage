// Copies of attachments an app keeps out of others' reach: one regular file at most maxCopiedBytes, and no folder
// left behind when nothing is copied.

@testable import App
import Darwin
import Foundation
import Testing

@Suite struct CopyOutTests {
  private func copyFolders() -> Set<String> {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(CopyFolder.whatsAppMedia.rawValue).path
    // try?: no parent folder yet means no copies.
    return Set((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [])
  }

  @Test func aRegularFileIsCopiedIntoAFolderOfItsOwn() throws {
    let source = try TemporaryFolder()
    let file = try source.file("photo.jpg", contents: "image")
    // Into a kind of its own, so the other test's check that refusals leave no folder does not see this copy.
    let copy = try copyOut(URL(fileURLWithPath: file), to: .messagesAttachments, what: "The file")
    // A copy left behind only takes space.
    defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
    #expect(try String(contentsOf: copy, encoding: .utf8) == "image")
    #expect(copy.lastPathComponent == "photo.jpg")
  }

  @Test func aFolderOrAFileTooLargeIsRefusedAndLeavesNothing() throws {
    let source = try TemporaryFolder()
    try source.folder("Album")
    try source.file("Album/inside.jpg", contents: "image")
    let large = try source.file("large.mov")
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: large))
    try handle.truncate(atOffset: UInt64(maxCopiedBytes) + 1)
    try handle.close()
    let before = copyFolders()
    #expect { try copyOut(URL(fileURLWithPath: source.path + "/Album"), to: .whatsAppMedia, what: "The file") } throws: {
      ($0 as? HelperError)?.code == "not_found"
    }
    #expect { try copyOut(URL(fileURLWithPath: large), to: .whatsAppMedia, what: "The file") } throws: {
      ($0 as? HelperError)?.message.contains("larger than") == true
    }
    #expect { try copyOut(URL(fileURLWithPath: source.path + "/missing"), to: .whatsAppMedia, what: "The file") } throws: {
      ($0 as? HelperError)?.code == "not_found"
    }
    #expect(copyFolders() == before)
  }

  @Test func aRequestOutOfTimeCopiesNothing() throws {
    let source = try TemporaryFolder()
    let file = try source.file("note.txt", contents: "text")
    var descriptors: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { throw TestFailure("socketpair failed") }
    let connection = Connection(descriptor: descriptors[0])
    defer {
      connection.close()
      close(descriptors[0])
      close(descriptors[1])
    }
    connection.begin(generation: 0, id: "1", deadline: Date().addingTimeInterval(-1))
    let before = copyFolders()
    #expect {
      try withCurrentConnection(connection) { try copyOut(URL(fileURLWithPath: file), to: .whatsAppMedia, what: "The file") }
    } throws: { ($0 as? HelperError)?.code == "expired" }
    #expect(copyFolders() == before)
  }
}
