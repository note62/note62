import Testing

@testable import MarkdownKit

/// A header with an ID that lost a `---` line is left as it is: a second one never goes above it (docs/02).
@Suite struct BrokenHeaderTests {
    static let broken = [
        // The closing line is gone.
        "---\ntype: a\nsource: b\nid: c\n# Plan\n\nBody\n",
        "---\ntype: note\nsource: test\nid: 11111\n- [x] two\n![[a.png]]\n",
        "---\r\nid: c\r\ntags:\r\n  - x\r\n",
        "\u{FEFF}---\nid: c",
        // The opening line is gone.
        "type: a\nsource: b\nid: c\n---\nBody\n",
        "id: c\n---\n",
        "tags:\n  - x\nid: c\n\u{2014}\nBody\n",
    ]

    static let whole = [
        // A horizontal rule with ordinary text is not a header.
        "---\n\nSome text\n", "---\nSome ordinary text\n", "---\n", "---\nTitle: x\n\nBody\n",
        // The `id:` is far from the start: after a blank line or after text.
        "---\n\nid: c\n", "---\nText\nid: c\n", "Text\nid: c\n---\n", "- id: c\n---\n", "Body\n\n---\nid: c\n",
    ]

    @Test(arguments: broken) func takesNoSecondHeader(text: String) {
        #expect(NoteIdentity.startsWithDamagedHeader(text))
        #expect(NoteIdentity.settingID("new", in: text) == nil)
        #expect(NoteIdentity.settingID("new", in: text, replacing: true) == nil)
    }

    @Test(arguments: whole) func stillGetsAnID(text: String) throws {
        #expect(!NoteIdentity.startsWithDamagedHeader(text))
        let written = try #require(NoteIdentity.settingID("new", in: text))
        #expect(NoteIdentity.state(in: written) == .valid("new"))
    }

    /// A later rule closes the block for the parser; no header is added above it either.
    @Test func aBlockClosedByALaterRuleIsLeftAlone() {
        let text = "---\ntype: a\nid: c\n# Plan\n\n| x |\n\n---\n"
        #expect(NoteIdentity.settingID("new", in: text) ?? text == text)
    }
}
