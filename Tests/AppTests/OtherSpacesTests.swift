import Foundation
import Testing

@testable import App

struct OtherSpacesTests {
  // The layout is macOS's own: the process, nothing, the kind of element, and the app's number for it.
  @Test func namesAnElementTheWayMacOSDoes() {
    let token = OtherSpaces.token(pid: 0x0102_0304, number: 0x0a)
    #expect(Array(token) == [4, 3, 2, 1, 0, 0, 0, 0, 0x6f, 0x63, 0x6f, 0x63, 10, 0, 0, 0, 0, 0, 0, 0])
  }
}
