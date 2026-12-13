import Testing

@testable import MCPKit

/// `append_to_note` without a heading adds a separator only when the note does not end with a line ending of any kind.
@Suite struct AppendLineEndingTests {
    @Test func aNoteThatEndsWithALoneCRGetsNoExtraBlankLine() throws {
        let change = try appended("c", to: "a\rb\r", heading: nil)
        #expect(change.text == "a\rb\rc\r")
    }

    @Test func aNoteWithoutAFinalEndingGetsTheSeparator() throws {
        let change = try appended("c", to: "a\rb", heading: nil)
        #expect(change.text == "a\rb\rc\r")
    }

    @Test func aBlankLineAfterALoneCRAtTheEndOfAMixedNoteSurvives() throws {
        let change = try appended("\nx", to: "a\nb\nc\r", heading: nil)
        #expect(change.text == "a\nb\nc\r\rx\n")
        #expect(change.text.replacingOccurrences(of: "\r", with: "\n") == "a\nb\nc\n\nx\n")
    }
}
