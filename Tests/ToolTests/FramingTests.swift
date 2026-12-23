import Foundation
import HelperLink
import Testing

@Suite struct FramingTests {
  @Test func putsLinesTogetherFromChunks() {
    var framer = LineFramer()
    #expect(framer.lines(in: Data("{\"a\"".utf8)).isEmpty)
    #expect(framer.lines(in: Data(":1}\r\n\n{\"b\":2}\n{\"c".utf8)) == ["{\"a\":1}", "{\"b\":2}"])
    #expect(framer.remainder == Data("{\"c".utf8))
    #expect(framer.lines(in: Data("\":\"\u{2028}\"}\n".utf8)) == ["{\"c\":\"\u{2028}\"}"])
  }

  // A picture of a large window. Searching from its start at every chunk took over a second. Four times the length takes about
  // four times the work, and sixteen times when it starts over. The thread's own time does not depend on how busy the Mac is.
  @Test func takesALongLineInTimeThatGrowsWithItsLength() {
    let chunk = Data(repeating: 0x41, count: 65536)
    func work(chunks: Int) -> UInt64 {
      (0..<2).map { _ in
        var framer = LineFramer()
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for _ in 0..<chunks { _ = framer.lines(in: chunk) }
        let spent = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began
        #expect(framer.lines(in: Data([0x0A])).first?.utf8.count == chunks * 65536)
        return spent
      }.min() ?? 0
    }
    #expect(work(chunks: 200) < 9 * work(chunks: 50))
  }
}
