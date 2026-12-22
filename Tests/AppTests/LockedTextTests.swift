// Finding a place by the text in a window's picture, and telling what changed between two pictures.

@testable import App
import CoreGraphics
import Testing

@Suite struct LockedTextTests {
  private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, confidence: Double = 1) -> RecognizedLine {
    RecognizedLine(text: text, confidence: confidence, frame: CGRect(x: x, y: y, width: 60, height: 14))
  }

  @Test func onlyALineThatSaysJustTheNameCounts() {
    let save = line("Save", 100, 10)
    #expect(lockedMatch("save", near: nil, in: [line("Don't Save", 0, 10), save]) == .one(save))
    #expect(lockedMatch("Save", near: nil, in: [line("Don't Save", 0, 10)]) == .none(closest: [line("Don't Save", 0, 10)]))
    #expect(lockedMatch("Save", near: nil, in: [line("Save", 0, 10, confidence: 0.3)]) == .none(closest: [line("Save", 0, 10, confidence: 0.3)]))
  }

  @Test func severalAreToldApartByWhatIsInTheSameRow() {
    let first = line("Remove", 300, 10), second = line("Remove", 300, 30)
    let lines = [line("Alpha", 0, 10), first, line("Beta", 0, 31), second]
    #expect(lockedMatch("Remove", near: nil, in: lines) == .several([first, second]))
    // The other button is as near in a straight line as makes no difference.
    #expect(lockedMatch("Remove", near: "Beta", in: lines) == .one(second))
    #expect(lockedMatch("Remove", near: "Gamma", in: lines) == .none(closest: []))
  }

  // The row of Beta has no button, and Alpha's is the only one left.
  @Test func nearNeverReachesIntoAnotherRow() {
    let remove = line("Remove", 300, 10)
    #expect(lockedMatch("Remove", near: "Beta", in: [line("Alpha", 0, 10), remove, line("Beta", 0, 31)]) == .none(closest: [remove]))
    #expect(lockedMatch("Remove", near: "Beta", in: [line("Beta", 0, 10), remove, line("Beta", 0, 50), line("Remove", 300, 50)]) == .several([remove, line("Remove", 300, 50)]))
  }

  @Test func aWindowThatCouldNotBeCapturedIsNoEvidenceOfNoChange() throws {
    let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let windows = [1, 2].map { LockedWindow(number: $0, title: "W", bounds: .zero) }
    let before = LockedLook(windows: windows, images: [1: image, 2: image]), after = LockedLook(windows: windows, images: [1: image])
    #expect(lockedReport(before: before, after: before, header: "") { _ in [] }["changed"] as? Bool == false)
    #expect(lockedReport(before: before, after: after, header: "") { _ in [] }["unknown"] as? Bool == true)
  }

  @Test func textThatOnlyMovedIsNoChange() {
    let before = [line("Alpha", 0, 10), line("Beta", 0, 30)]
    let moved = textChange(from: before, to: [line("Alpha", 0, 50), line("Beta", 0, 70)])
    #expect(moved.added.isEmpty && moved.removed.isEmpty)
    let change = textChange(from: before, to: [line("Alpha", 0, 10), line("Alpha", 0, 30)])
    #expect(change.added == ["\"Alpha\" 30,37"])
    #expect(change.removed == ["\"Beta\""])
  }
}
