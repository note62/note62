import Foundation
import Testing

@testable import MarkdownKit

private let id = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"

private func state(_ text: String) -> NoteIDState { NoteIdentity.state(in: text) }

@Test func noteIDValid() {
    #expect(state("---\nnote62-id: \(id)\n---\nBody\n") == .valid(UUID(uuidString: id)!))
    #expect(state("---\ntitle: A\nnote62-id: \"\(id)\"\ntags: [x]\n---\n") == .valid(UUID(uuidString: id)!))
    #expect(state("---\nnote62-id: \(id.uppercased())\n---\n") == .valid(UUID(uuidString: id)!))
    #expect(state("\u{FEFF}---\r\nnote62-id: \(id)\r\n---\r\nBody\r\n") == .valid(UUID(uuidString: id)!))
}

@Test func noteIDMissing() {
    #expect(state("Body only\n") == .missing)
    #expect(state("---\ntitle: A\nid: \(id)\n---\n") == .missing)
    // Not at the start of the note: no frontmatter.
    #expect(state("Text\n---\nnote62-id: \(id)\n---\n") == .missing)
    // Not closed: no frontmatter.
    #expect(state("---\nnote62-id: \(id)\nBody\n") == .missing)
    // Nested under another key: not the ID of the note.
    #expect(state("---\nmeta:\n  note62-id: \(id)\n---\n") == .missing)
}

@Test func noteIDInvalid() {
    let invalid = [
        "---\nnote62-id: 42\n---\n",
        "---\nnote62-id:\n---\n",
        "---\nnote62-id: \"\"\n---\n",
        "---\nnote62-id: not-a-uuid\n---\n",
        "---\nnote62-id: [\(id)]\n---\n",
        "---\nnote62-id:\n  - \(id)\n---\n",
        "---\nnote62-id: { a: 1 }\n---\n",
        "---\nnote62-id: \" \(id)\"\n---\n",
        "---\nnote62-id: \(id.replacingOccurrences(of: "-", with: ""))\n---\n",
        "---\nnote62-id: |\n  \(id)\n---\n",
        // Repeated: the YAML is invalid, the key lines are still found.
        "---\nnote62-id: \(id)\nnote62-id: \(id)\n---\n",
        // Valid key, but the YAML around it is not.
        "---\nnote62-id: \(id)\ntitle: [unclosed\n---\n",
    ]
    for text in invalid { #expect(state(text) == .invalid, "\(text)") }
}

@Test func noteIDKeyLinesOfRepeatedKey() throws {
    let text = "---\ntitle: A\nnote62-id: 1\n'note62-id': 2\n---\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteIDKeyLines == [2, 3])
    #expect(frontmatter.hiddenNoteIDLines == nil)
}

@Test func hiddenLinesOfTheID() throws {
    let alone = try #require(MarkdownDocument("---\nnote62-id: \(id)\n---\n# Title\n").frontmatter)
    #expect(alone.hiddenNoteIDLines == 0...2)
    let blankAround = try #require(MarkdownDocument("---\n\nnote62-id: \(id)\n  \n---\nx\n").frontmatter)
    #expect(blankAround.hiddenNoteIDLines == 0...4)
    let withTitle = try #require(MarkdownDocument("---\ntitle: A\nnote62-id: \(id)\n---\n").frontmatter)
    #expect(withTitle.hiddenNoteIDLines == 2...2)
    // A comment is something the user wrote: only the key line goes.
    let withComment = try #require(MarkdownDocument("---\n# mine\nnote62-id: \(id)\n---\n").frontmatter)
    #expect(withComment.hiddenNoteIDLines == 2...2)
}

@Test func visibleTextLeavesOutTheID() {
    #expect(NoteIdentity.visibleText("---\nnote62-id: \(id)\n---\n# Title\nOne two\n") == "# Title\nOne two\n")
    #expect(
        NoteIdentity.visibleText("---\ntitle: A\nnote62-id: \(id)\n---\nBody") == "---\ntitle: A\n---\nBody")
    #expect(NoteIdentity.visibleText("---\nnote62-id: 7\n---\nBody") == "---\nnote62-id: 7\n---\nBody")
    #expect(NoteIdentity.visibleText("No frontmatter") == "No frontmatter")
}

@Test func blankingKeepsLineNumbersAndLineEndings() {
    let text = "---\r\ntitle: A\r\nnote62-id: \(id)\r\n---\r\nBody\r\n"
    let blanked = NoteIdentity.blankingHiddenLines(text, frontmatter: MarkdownDocument(text).frontmatter)
    #expect(blanked == "---\r\ntitle: A\r\n\r\n---\r\nBody\r\n")
    let alone = "---\nnote62-id: \(id)\n---\nBody"
    #expect(NoteIdentity.blankingHiddenLines(alone, frontmatter: MarkdownDocument(alone).frontmatter) == "\n\n\nBody")
}

@Test func indentedTopLevelKeys() throws {
    let text = "---\n  title: A\n  note62-id: \(id)\n---\nBody\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteID == UUID(uuidString: id))
    #expect(frontmatter.hiddenNoteIDLines == 2...2)
    // A deeper key belongs to a nested value, not to the top level.
    let nested = try #require(MarkdownDocument("---\nnote62-id: \(id)\nparent:\n  note62-id: x\n---\n").frontmatter)
    #expect(nested.noteIDKeyLines == [1])
    #expect(nested.noteID == UUID(uuidString: id))
}

@Test func standaloneCarriageReturns() {
    let alone = "---\rnote62-id: \(id)\r---\rBody one\r"
    #expect(NoteIdentity.visibleText(alone) == "Body one\r")
    #expect(
        NoteIdentity.blankingHiddenLines(alone, frontmatter: MarkdownDocument(alone).frontmatter) == "\r\r\rBody one\r")
    let withTitle = "---\rtitle: A\rnote62-id: \(id)\r---\rBody"
    #expect(NoteIdentity.visibleText(withTitle) == "---\rtitle: A\r---\rBody")
}

@Test func flowMappingID() throws {
    let text = "---\n{note62-id: \(id), title: A}\n---\nBody\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteID == UUID(uuidString: id))
    // It shares its line with other properties: nothing is hidden.
    #expect(frontmatter.hiddenNoteIDLines == nil)
    #expect(NoteIdentity.visibleText(text) == text)
}

@Test func multilineFlowMappingID() throws {
    // The key starts a line, but the line holds another property too: it stays in the search and in the counts.
    let text = "---\n{\nnote62-id: \(id), summary: orchard\n}\n---\nBody\n"
    let frontmatter = try #require(MarkdownDocument(text).frontmatter)
    #expect(frontmatter.noteID == UUID(uuidString: id))
    #expect(frontmatter.hiddenNoteIDLines == nil)
    #expect(NoteIdentity.visibleText(text) == text)
    #expect(NoteIdentity.blankingHiddenLines(text, frontmatter: frontmatter) == text)
}
