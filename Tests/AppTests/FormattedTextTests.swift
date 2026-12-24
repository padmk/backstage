// What counts as text in a field of formatted text.

import Foundation
import Testing

@testable import App

@Suite struct FormattedTextTests {
  @Test func aFieldOfSpacesHoldsText() {
    #expect(hasText("   "))
    #expect(!hasText("\u{FEFF}\n"))
  }
}
