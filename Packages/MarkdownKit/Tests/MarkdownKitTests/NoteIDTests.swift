import Foundation
import Testing

@testable import MarkdownKit

private let id = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"

private func state(_ text: String) -> NoteIDState { NoteIdentity.state(in: text) }

@Test func noteIDValid() {
    #expect(state("---\nid: \(id)\n---\nBody\n") == .valid(id))
    #expect(state("---\ntitle: A\nid: \"\(id)\"\ntags: [x]\n---\n") == .valid(id))
    // As written: the case and the form are kept.
    #expect(state("---\nid: \(id.uppercased())\n---\n") == .valid(id.uppercased()))
    #expect(state("\u{FEFF}---\r\nid: \(id)\r\n---\r\nBody\r\n") == .valid(id))
}

@Test func anyValueOfOneLineIsTheID() {
    #expect(state("---\nid: meeting-notes\n---\n") == .valid("meeting-notes"))
    #expect(state("---\nid: Note one\n---\n") == .valid("Note one"))
    #expect(state("---\nid: 42\n---\n") == .valid("42"))
    #expect(state("---\nid: 007 # mine\n---\n") == .valid("007"))
    #expect(state("---\nid: 2026-12-21\n---\n") == .valid("2026-12-21"))
    #expect(state("---\nid: true\n---\n") == .valid("true"))
    #expect(state("---\nid: 0x1F\n---\n") == .valid("0x1F"))
    #expect(state("---\nid: \" \(id)\"\n---\n") == .valid(" \(id)"))
    #expect(state("---\nid: 'a: b'\n---\n") == .valid("a: b"))
}

@Test func noteIDMissing() {
    #expect(state("Body only\n") == .missing)
    #expect(state("---\ntitle: A\nnote62-id: \(id)\n---\n") == .missing)
    // Not at the start of the note: no frontmatter.
    #expect(state("Text\n---\nid: \(id)\n---\n") == .missing)
    // Not closed: no frontmatter.
    #expect(state("---\nid: \(id)\nBody\n") == .missing)
    // Nested under another key: not the ID of the note.
    #expect(state("---\nmeta:\n  id: \(id)\n---\n") == .missing)
    // Empty: no ID.
    for empty in ["id:", "id: \"\"", "id: ''", "id: null", "id: ~", "id: \"  \""] {
        #expect(state("---\n\(empty)\n---\n") == .missing, "\(empty)")
    }
}

@Test func noteIDUnreadable() {
    let unreadable = [
        "---\nid: [\(id)]\n---\n",
        "---\nid:\n  - \(id)\n---\n",
        "---\nid: { a: 1 }\n---\n",
        "---\nid: |\n  \(id)\n---\n",
        "---\nid: one\n  two\n---\n",
        // Repeated: the YAML is invalid, the key lines are still found.
        "---\nid: \(id)\nid: \(id)\n---\n",
        // A key, but the YAML around it cannot be read.
        "---\nid: \(id)\ntitle: [unclosed\n---\n",
    ]
    for text in unreadable { #expect(state(text) == .unreadable, "\(text)") }
}

@Test func noteIDKeyLinesOfRepeatedKey() throws {
    let text = "---\ntitle: A\nid: 1\n'id': 2\n---\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteIDKeyLines == [2, 3])
    #expect(frontmatter.hiddenNoteIDLines == nil)
    // Another key that starts with the same letters is not the key.
    let other = try #require(MarkdownDocument("---\nidea: x\nid_old: y\n---\n").frontmatter)
    #expect(other.noteIDKeyLines.isEmpty)
    #expect(other.noteIDState == .missing)
}

@Test func hiddenLinesOfTheID() throws {
    let alone = try #require(MarkdownDocument("---\nid: \(id)\n---\n# Title\n").frontmatter)
    #expect(alone.hiddenNoteIDLines == 0...2)
    let blankAround = try #require(MarkdownDocument("---\n\nid: \(id)\n  \n---\nx\n").frontmatter)
    #expect(blankAround.hiddenNoteIDLines == 0...4)
    let withTitle = try #require(MarkdownDocument("---\ntitle: A\nid: \(id)\n---\n").frontmatter)
    #expect(withTitle.hiddenNoteIDLines == 2...2)
    // A comment is something the user wrote: only the key line goes.
    let withComment = try #require(MarkdownDocument("---\n# mine\nid: \(id)\n---\n").frontmatter)
    #expect(withComment.hiddenNoteIDLines == 2...2)
}

@Test func visibleTextLeavesOutTheID() {
    #expect(NoteIdentity.visibleText("---\nid: \(id)\n---\n# Title\nOne two\n") == "# Title\nOne two\n")
    #expect(NoteIdentity.visibleText("---\ntitle: A\nid: \(id)\n---\nBody") == "---\ntitle: A\n---\nBody")
    #expect(NoteIdentity.visibleText("---\nid: seven\n---\nBody") == "Body")
    #expect(NoteIdentity.visibleText("---\nid: [7]\n---\nBody") == "---\nid: [7]\n---\nBody")
    #expect(NoteIdentity.visibleText("No frontmatter, id") == "No frontmatter, id")
}

@Test func blankingKeepsLineNumbersAndLineEndings() {
    let text = "---\r\ntitle: A\r\nid: \(id)\r\n---\r\nBody\r\n"
    let blanked = NoteIdentity.blankingHiddenLines(text, frontmatter: MarkdownDocument(text).frontmatter)
    #expect(blanked == "---\r\ntitle: A\r\n\r\n---\r\nBody\r\n")
    let alone = "---\nid: \(id)\n---\nBody"
    #expect(NoteIdentity.blankingHiddenLines(alone, frontmatter: MarkdownDocument(alone).frontmatter) == "\n\n\nBody")
}

@Test func indentedTopLevelKeys() throws {
    let text = "---\n  title: A\n  id: \(id)\n---\nBody\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteID == id)
    #expect(frontmatter.hiddenNoteIDLines == 2...2)
    // A deeper key belongs to a nested value, not to the top level.
    let nested = try #require(MarkdownDocument("---\nid: \(id)\nparent:\n  id: x\n---\n").frontmatter)
    #expect(nested.noteIDKeyLines == [1])
    #expect(nested.noteID == id)
}

@Test func standaloneCarriageReturns() {
    let alone = "---\rid: \(id)\r---\rBody one\r"
    #expect(NoteIdentity.visibleText(alone) == "Body one\r")
    #expect(
        NoteIdentity.blankingHiddenLines(alone, frontmatter: MarkdownDocument(alone).frontmatter) == "\r\r\rBody one\r")
    let withTitle = "---\rtitle: A\rid: \(id)\r---\rBody"
    #expect(NoteIdentity.visibleText(withTitle) == "---\rtitle: A\r---\rBody")
}

@Test func flowMappingID() throws {
    let text = "---\n{id: \(id), title: A}\n---\nBody\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteID == id)
    // It shares its line with other properties: nothing is hidden.
    #expect(frontmatter.hiddenNoteIDLines == nil)
    #expect(NoteIdentity.visibleText(text) == text)
}

@Test func aQuotedValueHasToCloseOnItsKeyLine() {
    // YAML folds the lines into `one two`: no ID of one line.
    #expect(NoteIdentity.state(in: "---\nid: \"one\ntwo\"\n---\n") == .unreadable)
    #expect(NoteIdentity.state(in: "---\nid: 'one\ntwo'\ntitle: A\n---\n") == .unreadable)
    #expect(NoteIdentity.state(in: "---\nid: \"one # two\"\n---\n") == .valid("one # two"))
}

@Test func flowMappingIDIsReadAsWritten() {
    // A number is the ID as written, as in a block mapping; a quoted value may hold the separators of the mapping.
    #expect(NoteIdentity.state(in: "---\n{id: 007}\n---\n") == .valid("007"))
    #expect(NoteIdentity.state(in: "---\n{id: 0x1F, title: A}\n---\n") == .valid("0x1F"))
    #expect(NoteIdentity.state(in: "---\n{title: \"id: x\", id: \"a, b}\"}\n---\n") == .valid("a, b}"))
    #expect(NoteIdentity.state(in: "---\n{title: id, id: plan}\n---\n") == .valid("plan"))
    #expect(NoteIdentity.state(in: "---\n{\"id\":\"meeting\"}\n---\n") == .valid("meeting"))
    #expect(NoteIdentity.state(in: "---\n{title: John's notes, id: meeting}\n---\n") == .valid("meeting"))
    #expect(NoteIdentity.state(in: "---\n{title: 'it''s, id: x', id: \"a\\\"b\"}\n---\n") == .valid("a\"b"))
    // A flow mapping over several lines whose key starts a line.
    #expect(NoteIdentity.state(in: "---\n{\nid: 007, title: A\n}\n---\n") == .valid("007"))
    // A nested value opened on an earlier line closes on the line of the key.
    #expect(NoteIdentity.state(in: "---\n{title: {a: 1,\n  b: 2}, id: meeting}\n---\n") == .valid("meeting"))
    #expect(NoteIdentity.state(in: "---\n{\nid: 007\n}\n---\n") == .valid("007"))
    // A value that goes on in the next line is not one line of text.
    #expect(NoteIdentity.state(in: "---\n{id: plan\n  seven}\n---\n") == .unreadable)
}

@Test func aCommentInAFlowMappingIsSkipped() {
    // A `#` at the start or after a blank starts a comment up to the end of the line (#1079).
    #expect(NoteIdentity.state(in: "---\n{title: A, # }\n id: meeting}\n---\n") == .valid("meeting"))
    #expect(NoteIdentity.state(in: "---\n{title: A, # {[\"'\n id: meeting}\n---\n") == .valid("meeting"))
    #expect(NoteIdentity.state(in: "---\n{id: meeting # the template\n}\n---\n") == .valid("meeting"))
    // A `#` in a quoted scalar or in a plain one without a blank before it is text.
    #expect(NoteIdentity.state(in: "---\n{title: \"A # }\", id: meeting}\n---\n") == .valid("meeting"))
    #expect(NoteIdentity.state(in: "---\n{title: 'A #', id: \"a #b\"}\n---\n") == .valid("a #b"))
    #expect(NoteIdentity.state(in: "---\n{title: a#b, id: meeting}\n---\n") == .valid("meeting"))
    #expect(NoteIdentity.state(in: "---\n{title: A, id: a#b}\n---\n") == .valid("a#b"))
}

@Test func multilineFlowMappingID() throws {
    // The key starts a line, but the line holds another property too: it stays in the search and in the counts.
    let text = "---\n{\nid: \(id), summary: orchard\n}\n---\nBody\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteID == id)
    #expect(frontmatter.hiddenNoteIDLines == nil)
    #expect(NoteIdentity.visibleText(text) == text)
    #expect(NoteIdentity.blankingHiddenLines(text, frontmatter: frontmatter) == text)
}
