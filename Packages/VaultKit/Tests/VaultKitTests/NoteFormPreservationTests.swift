import Foundation
import Testing

@testable import VaultKit

/// A note keeps its BOM and its line endings when it is saved; a new note is UTF-8 without BOM with `\n` (issue 252).
@Suite struct NoteFormPreservationTests {
    private func stored(_ text: String, like original: String?) -> String {
        // Decoded as it is: `String(bytes:encoding:)` would drop the BOM.
        let data = NoteText.stored(text, like: original.map { Data($0.utf8) })
        return String(validating: [UInt8](data), as: UTF8.self) ?? "?"
    }

    // MARK: - NoteText.stored

    @Test func aNewNoteIsPlain() {
        #expect(stored("a\nb", like: nil) == "a\nb\n")
        #expect(stored("\u{FEFF}a\r\nb", like: "") == "a\nb\n")
    }

    @Test func anLFNoteWithoutBOMStaysThatWay() {
        #expect(stored("a\nb\nc", like: "a\nb\n") == "a\nb\nc\n")
    }

    @Test func theBOMIsKept() {
        #expect(stored("a\nb", like: "\u{FEFF}a\nb\n") == "\u{FEFF}a\nb\n")
    }

    @Test func crlfIsKeptAndNewLinesGetIt() {
        #expect(stored("a\nX\nc\nd", like: "a\r\nb\r\nc\r\n") == "a\r\nX\r\nc\r\nd\r\n")
    }

    @Test func aLoneCRIsKept() {
        #expect(stored("a\nb\nc", like: "a\rb\r") == "a\rb\rc\r")
    }

    @Test func theTextMayAlreadyHaveCRLF() {
        #expect(stored("a\r\nb\r\n", like: "a\r\nb\r\n") == "a\r\nb\r\n")
    }

    @Test func mixedEndingsStayLineByLine() {
        let original = "a\r\nb\nc\r\nd\n"
        #expect(stored("a\nb\nc\nd", like: original) == original)
    }

    @Test func aLineEditedInAMixedNoteKeepsItsEnding() {
        #expect(stored("a\nB\nc\nd", like: "a\r\nb\nc\r\nd\n") == "a\r\nB\nc\r\nd\n")
        #expect(stored("a\nb\nC\nd", like: "a\r\nb\nc\r\nd\n") == "a\r\nb\nC\r\nd\n")
    }

    @Test func aNewLineInAMixedNoteGetsTheEndingOfMostLines() {
        // Three CRLF and one LF: the new line is CRLF, the others stay as they were.
        #expect(stored("a\nnew\nb\nc\nd", like: "a\r\nb\nc\r\nd\r\n") == "a\r\nnew\r\nb\nc\r\nd\r\n")
        // Two and two: the ending of the first line wins.
        #expect(stored("a\nnew\nb\nc\nd", like: "a\r\nb\nc\r\nd\n") == "a\r\nnew\r\nb\nc\r\nd\n")
        #expect(stored("a\nnew\nb\nc\nd", like: "a\nb\r\nc\nd\r\n") == "a\nnew\nb\r\nc\nd\r\n")
    }

    @Test func removedLinesTakeTheirEndingsWithThem() {
        #expect(stored("a\nc", like: "a\r\nb\nc\r\n") == "a\r\nc\r\n")
    }

    @Test func theLastLineWithoutAnEndingGetsTheDominantOne() {
        #expect(stored("a\nb\nc", like: "a\r\nb\r\nc") == "a\r\nb\r\nc\r\n")
        #expect(stored("a\nb\nc", like: "\u{FEFF}a\r\nb\nc") == "\u{FEFF}a\r\nb\nc\r\n")
    }

    @Test func theFinalNewlineIsNormalized() {
        #expect(stored("a\n\n\n", like: "a\r\n\r\n\r\n") == "a\r\n")
    }

    @Test func anEmptyTextKeepsTheBOM() {
        #expect(stored("", like: "\u{FEFF}a\r\n") == "\u{FEFF}")
    }

    @Test func aFileThatIsNotUTF8IsKeptByBytes() {
        // Another editor's file is compared by bytes, so no decoding is needed to see its endings.
        let original = Data([0xEF, 0xBB, 0xBF, 0x61, 0xFF, 0x0D, 0x0A])
        #expect(NoteText.stored("a\n", like: original) == Data([0xEF, 0xBB, 0xBF, 0x61, 0x0D, 0x0A]))
    }

    // MARK: - The writes of the vault

    @Test func writeNoteKeepsTheFormOfAnExistingNote() throws {
        try withVault { vault, folder in
            try folder.writeData("a.md", Data("\u{FEFF}one\r\ntwo\r\n".utf8))
            let written = try vault.writeNote("one\ntwo\nthree\n", to: "a.md")
            #expect(written == "one\ntwo\nthree\n")
            #expect(try folder.read("a.md") == Data("\u{FEFF}one\r\ntwo\r\nthree\r\n".utf8))
        }
    }

    @Test func writeNoteCreatesANewNotePlain() throws {
        try withVault { vault, folder in
            try vault.writeNote("\u{FEFF}one\r\ntwo", to: "new.md")
            #expect(try folder.read("new.md") == Data("one\ntwo\n".utf8))
        }
    }

    @Test func aNoteRecreatedAfterItWasRemovedIsPlain() throws {
        try withVault { vault, folder in
            try vault.writeNote("one\r\n", to: "gone.md", ifUnchangedFrom: "one\r\n")
            #expect(try folder.read("gone.md") == Data("one\n".utf8))
        }
    }

    @Test func replaceNoteKeepingFormKeepsTheFormAndChecksTheContent() throws {
        try withVault { vault, folder in
            try folder.writeData("a.md", Data("\u{FEFF}one\r\ntwo\r\n".utf8))
            try vault.replaceNoteKeepingForm("one\nTWO\n", at: "a.md", ifUnchangedFrom: "one\r\ntwo\r\n")
            #expect(try folder.read("a.md") == Data("\u{FEFF}one\r\nTWO\r\n".utf8))
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.replaceNoteKeepingForm("x\n", at: "a.md", ifUnchangedFrom: "something else\n")
            }
            #expect(try folder.read("a.md") == Data("\u{FEFF}one\r\nTWO\r\n".utf8))
        }
    }

    @Test func theFormComesFromTheFileThatIsReplaced() throws {
        // The file was rewritten as CRLF by another program after the editor read it: the content is the same
        // (normalized), so the save goes through and keeps what is on the disk now.
        try withVault { vault, folder in
            try folder.writeData("a.md", Data("one\r\ntwo\r\n".utf8))
            try vault.replaceNoteKeepingForm("one\ntwo\nthree\n", at: "a.md", ifUnchangedFrom: "one\ntwo\n")
            #expect(try folder.read("a.md") == Data("one\r\ntwo\r\nthree\r\n".utf8))
        }
    }

    @Test func theWriteIsRecordedAsOwnWithTheNormalizedText() throws {
        try withVault { vault, folder in
            try folder.writeData("a.md", Data("one\r\n".utf8))
            try vault.writeNote("one\ntwo\n", to: "a.md")
            #expect(vault.ownWrites.contains("one\ntwo\n", at: "a.md"))
        }
    }
}
