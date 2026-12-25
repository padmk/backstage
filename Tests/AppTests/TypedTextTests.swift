import ApplicationServices
import Testing
@testable import App

@Suite struct TypedTextTests {
  @Test func onlyTheWholeTextCountsAsTyped() {
    #expect(showsTyped("ABC", in: "bold textABC", from: "bold text", at: nil))
    #expect(!showsTyped("ABCDEF", in: "ABC", from: "", at: nil))
    #expect(!showsTyped("ABC", in: "bold text", from: "bold text", at: nil))
    // A text that was there already shows nothing by itself.
    #expect(!showsTyped("ABC", in: "ABC!", from: "ABC", at: nil))
    #expect(showsTyped("ABC", in: "ABC ABC", from: "ABC ", at: nil))
    // Cut, though what is left has the typed text once more.
    #expect(!showsTyped("11", in: "111", from: "11", at: CFRange(location: 2, length: 0)))
    // The app went on with the word.
    #expect(showsTyped("back", in: "open backstage", from: "open ", at: CFRange(location: 5, length: 0)))
    // At another place than the one meant, and without its space.
    #expect(!showsTyped("X", in: "abcX", from: "abc", at: CFRange(location: 0, length: 0)))
    #expect(!showsTyped("a b", in: "textab", from: "text", at: CFRange(location: 4, length: 0)))
    // Put into the middle of the same letters.
    #expect(showsTyped("ab", in: "aabbab", from: "abab", at: CFRange(location: 1, length: 0)))
  }

  @Test func whatAppsChangeByThemselvesIsNoOtherText() {
    #expect(showsTyped(" more \"now\"", in: "text\u{a0}more “now”", from: "text", at: nil))
    #expect(showsTyped("ls -la /tmp", in: "$ ls -la /t\nmp", from: "$ ", at: nil, wraps: true))
    #expect(showsTyped("hello", in: "hello", from: "\u{FEFF}\n", at: CFRange(location: 0, length: 0)))
    #expect(showsTyped(" ", in: "a b", from: "ab", at: CFRange(location: 1, length: 0)))
    #expect(showsTyped("ls", in: "$ ls\nfile", from: "$ ", at: nil, wraps: true))
  }

  @Test func otherSpacesAndBreaksAreOtherText() {
    let all = CFRange(location: 0, length: 9), one = CFRange(location: 1, length: 0)
    #expect(!showsTyped("pay\n10", in: "pay1\n0", from: "bold text", at: all, isWhole: true))
    #expect(!showsTyped("    return", in: "return", from: "bold text", at: all, isWhole: true))
    #expect(!showsTyped("    return", in: "return", from: "", at: nil))
    #expect(!showsTyped(" ", in: "aXb", from: "ab", at: one))
    #expect(!showsTyped("X", in: "a\nXb", from: "ab", at: one))
    #expect(!showsTyped("  ", in: " ", from: "", at: nil))
    #expect(showsTyped("  ", in: "\u{a0} ", from: "", at: nil))
    #expect(!showsTyped("  ", in: " \n ", from: "old", at: CFRange(location: 0, length: 3), isWhole: true))
    #expect(!showsTyped("  ", in: "   ", from: "old", at: CFRange(location: 0, length: 3), isWhole: true))
    #expect(!showsTyped("\n\n", in: "", from: "old", at: CFRange(location: 0, length: 3), isWhole: true))
    #expect(!showsTyped("\n ", in: " \n", from: "old", at: CFRange(location: 0, length: 3), isWhole: true))
    #expect(!showsTyped("  ", in: "A\n\nC", from: "A\nB\nC", at: CFRange(location: 2, length: 1)))
    #expect(showsTyped("  ", in: "A\n  \nC", from: "A\nB\nC", at: CFRange(location: 2, length: 1)))
    #expect(!showsTyped("", in: "\n\n", from: "\n\n\n", at: CFRange(location: 0, length: 3), isWhole: true))
    #expect(!showsTyped("50", in: "Pay 550", from: "Pay 5", at: CFRange(location: 4, length: 1)))
    #expect(showsTyped("50", in: "Pay 50", from: "Pay 5", at: CFRange(location: 4, length: 1)))
    #expect(!saysSame("", "\n\n", isFormatted: true))
    #expect(saysSame("\n", "", isFormatted: true))
    #expect(showsTyped("a", in: "a", from: "  ", at: CFRange(location: 0, length: 2)))
    // Exact UTF-8 insertion into a long field takes the fast path and still matches Unicode.
    let long = String(repeating: "zażółć ", count: 5_000)
    #expect(showsTyped("🦊", in: long + "🦊", from: long, at: CFRange(location: (long as NSString).length, length: 0)))
  }

  @Test func controlCharactersNeverGoOutAsKeys() {
    for text in ["a\nb", "a\tb", "\u{3}", "\u{1B}[0m", "\u{7F}"] { #expect(throws: HelperError.self) { try requireTextForKeys(text) } }
    #expect(throws: Never.self) { try requireTextForKeys("Zażółć \u{200D}\u{1F98A} \u{A0}") }
  }

  @Test func aValueIsTheWholeText() {
    let all = CFRange(location: 0, length: 9)
    #expect(showsTyped("XYZ", in: "XYZ\n", from: "bold text", at: all, isWhole: true))
    #expect(!showsTyped("a b", in: "ab", from: "bold text", at: all, isWhole: true))
    #expect(!showsTyped("10\n20", in: "1020", from: "bold text", at: all, isWhole: true))
    #expect(showsTyped("a\n\nb", in: "a\nb\n", from: "bold text", at: all, isWhole: true))
    #expect(!showsTyped("XYZ", in: "XYZ text", from: "bold text", at: all, isWhole: true))
    #expect(showsTyped("", in: "\n", from: "bold text", at: all, isWhole: true))
    #expect(!showsTyped("", in: "text", from: "bold text", at: all, isWhole: true))
  }

  @Test func textIsFoundWhereverTheCursorWas() {
    #expect(showsAdded("y", in: "xy\n", from: "x\n"))
    #expect(showsAdded("again", in: "one\nagain\ntwo", from: "one\n\ntwo"))
    #expect(showsAdded("ab", in: "abab", from: "ab"))
    #expect(!showsAdded("again", in: "one\nagai\ntwo", from: "one\n\ntwo"))
    #expect(!showsAdded("again", in: "again two", from: "one two"))
    #expect(!showsAdded("again", in: "one two", from: "one two"))
    #expect(showsAdded(" 20", in: "Pay 1 20\n", from: "Pay 1\n"))
    #expect(!showsAdded(" 20", in: "Pay 120", from: "Pay 1"))
    #expect(!showsAdded("a b", in: "xab", from: "x"))
  }
}
