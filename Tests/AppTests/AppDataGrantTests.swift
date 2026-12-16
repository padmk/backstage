// A shared Settings request permits a check, never the operation itself.

@testable import App
import Foundation
import Testing

@Suite struct AppDataGrantTests {
  private func file(readable: Bool) throws -> String {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("backstage-appdata-\(UUID().uuidString)").path
    try Data("data".utf8).write(to: URL(fileURLWithPath: path))
    if !readable { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path) }
    return path
  }

  @Test func sharingTheSettingsPaneDoesNotListTheOtherApp() {
    let shown = appGrants(forListed: [whatsAppBundleId], everyApp: false)
    #expect(shown.map(\.id) == ["whatsapp"])
    #expect(appGrants(forListed: [], everyApp: false).isEmpty)
  }

  @Test func fullDiskAccessGrantedForOneAppCountsForAnother() throws {
    let path = try file(readable: true)
    defer { try? FileManager.default.removeItem(atPath: path) } // try?: a leftover temporary file harms nothing.
    #expect(appDataState(path: path, requests: [whatsAppBundleId]) == .granted)
    #expect(appDataState(path: path, requests: ["com.apple.MobileSMS"]) == .granted)
  }

  @Test func nothingIsReadBeforeTheUserOpensSettings() throws {
    let path = try file(readable: true)
    defer { try? FileManager.default.removeItem(atPath: path) } // try?: a leftover temporary file harms nothing.
    #expect(appDataState(path: path, requests: []) == .notAsked)
    #expect(appDataState(path: path, requests: ["unrelated"]) == .notAsked)
    #expect(appDataState(path: path + "-missing", requests: [whatsAppBundleId]) == .unknown)
  }

  @Test func anUnreadableFileIsDenied() throws {
    let path = try file(readable: false)
    defer { try? FileManager.default.removeItem(atPath: path) } // try?: a leftover temporary file harms nothing.
    #expect(appDataState(path: path, requests: ["com.apple.MobileSMS"]) == .denied)
    #expect(appDataState(path: path, requests: [whatsAppBundleId]) == .denied)
  }
}
