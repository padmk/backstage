import Foundation
import Testing
@testable import App

// A date picker's value is shown as text, and that text sets it.
@Test func dateValues() throws {
  let current = try #require(date(from: "2026-01-31 14:30:05", keeping: Date()))
  #expect(describeValue(current as NSDate) == "2026-01-31 14:30:05")
  func set(_ text: String) -> String? { date(from: text, keeping: current).flatMap { describeValue($0 as NSDate) } }
  #expect(set("2026-02-01 09:15") == "2026-02-01 09:15:00")
  #expect(set("2026-02-01T09:15:20") == "2026-02-01 09:15:20")
  #expect(set("2026-02-01") == "2026-02-01 14:30:05")
  #expect(set("09:15") == "2026-01-31 09:15:00")
  #expect(set("tomorrow") == nil)
  #expect(set("2026-13-40") == nil)
}
