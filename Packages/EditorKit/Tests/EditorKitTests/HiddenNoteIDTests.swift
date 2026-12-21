import Foundation
import Testing

@testable import EditorKit

/// The lines of the stable ID that the editor hides (docs/02, "Stable note ID").
@Suite("Hidden note ID")
struct HiddenNoteIDTests {
    private static let id = "0b7e7c1a-4f3e-4b8e-9c1d-2a3b4c5d6e7f"

    private func hidden(_ text: String) -> String? {
        let string = text as NSString
        return HiddenNoteID.range(in: string).map { string.substring(with: $0) }
    }

    @Test("only the ID line is hidden when the frontmatter holds more")
    func idLineAmongOthers() {
        let text = "---\ntitle: Plan\nnote62-id: \(Self.id)\ntags: [a]\n---\nBody\n"
        #expect(hidden(text) == "note62-id: \(Self.id)\n")
    }

    @Test("the whole frontmatter is hidden when the ID is all it holds")
    func onlyTheID() {
        let text = "---\nnote62-id: \(Self.id)\n---\n# Heading\n"
        #expect(hidden(text) == "---\nnote62-id: \(Self.id)\n---\n")
    }

    @Test("a frontmatter of only the ID at the end of the note is hidden through its last character")
    func onlyTheIDWithoutBody() {
        let text = "---\nnote62-id: \(Self.id)\n---"
        #expect(hidden(text) == text)
    }

    @Test("CRLF line breaks are hidden with the line")
    func crlf() {
        let text = "---\r\ntitle: Plan\r\nnote62-id: \(Self.id)\r\n---\r\nBody"
        #expect(hidden(text) == "note62-id: \(Self.id)\r\n")
    }

    @Test("nothing is hidden for a missing, invalid or repeated ID, or outside the frontmatter")
    func nothingHidden() {
        #expect(hidden("---\ntitle: Plan\n---\nBody") == nil)
        #expect(hidden("---\nnote62-id: not-a-uuid\n---\nBody") == nil)
        #expect(hidden("---\nnote62-id: \(Self.id)\nnote62-id: \(Self.id)\n---\n") == nil)
        #expect(hidden("Body\n---\nnote62-id: \(Self.id)\n---\n") == nil)
        #expect(hidden("---\nnote62-id: \(Self.id)\n") == nil)
        #expect(hidden("") == nil)
    }

    @Test("a long note that only starts with --- is not read to its end")
    func unclosedLongNote() {
        let text = "---\nnote62-id: \(Self.id)\n" + String(repeating: "line\n", count: 130_000)
        #expect(hidden(text) == nil)
    }

    @Test("a caret in the hidden lines goes after them, or before them when it moves backwards")
    func caret() {
        let hidden = NSRange(location: 16, length: 48)
        let caret = { (location: Int) in NSRange(location: location, length: 0) }
        // Down or right into the lines: after them.
        #expect(HiddenNoteID.adjusted(caret(16), from: caret(10), hidden: hidden) == caret(64))
        // Up or left into them: the end of the line above.
        #expect(HiddenNoteID.adjusted(caret(40), from: caret(70), hidden: hidden) == caret(15))
        // At the start of the note nothing is above: after them.
        let atStart = NSRange(location: 0, length: 40)
        #expect(HiddenNoteID.adjusted(caret(0), from: caret(50), hidden: atStart) == caret(40))
        // Outside the lines and selections of some length stay.
        #expect(HiddenNoteID.adjusted(caret(64), from: caret(70), hidden: hidden) == caret(64))
        #expect(HiddenNoteID.adjusted(caret(15), from: caret(10), hidden: hidden) == caret(15))
        let all = NSRange(location: 0, length: 100)
        #expect(HiddenNoteID.adjusted(all, from: caret(70), hidden: hidden) == all)
    }
}
