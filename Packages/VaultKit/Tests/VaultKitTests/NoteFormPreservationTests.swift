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

    @Test func aBlankLineAfterALoneCRSurvives() {
        // "a\r" followed by an empty line ending with LF would read as "a\r\n" and the empty line would vanish.
        #expect(stored("a\n\nc\n", like: "a\rb\nc\n") == "a\r\rc\n")
        let bytes = NoteText.stored("a\n\nc\n", like: Data("a\rb\nc\n".utf8))
        let text = String(validating: [UInt8](bytes), as: UTF8.self) ?? ""
        #expect(NoteText.normalized(text) == "a\n\nc\n")
    }

    @Test func removedLinesTakeTheirEndingsWithThem() {
        #expect(stored("a\nc", like: "a\r\nb\nc\r\n") == "a\r\nc\r\n")
    }

    @Test func aMissingFinalEndingStaysMissing() {
        // The text does not end with a newline either: nothing is added (no "No newline at end of file" diff).
        #expect(stored("a\nb\nc", like: "a\r\nb\r\nc") == "a\r\nb\r\nc")
        #expect(stored("a\nb\nc", like: "\u{FEFF}a\r\nb\nc") == "\u{FEFF}a\r\nb\nc")
        #expect(stored("a\nb\nc", like: "a\nb") == "a\nb\nc")
        #expect(stored("a\nb", like: "a\nb") == "a\nb")
    }

    @Test func aTypedNewlineAfterAMissingFinalEndingIsKept() {
        #expect(stored("a\nb\n", like: "a\r\nb") == "a\r\nb\r\n")
        #expect(stored("a\nb\n", like: "a\nb") == "a\nb\n")
    }

    @Test func aFinalEndingThatWasThereIsAddedBackAndOnlyOneStays() {
        #expect(stored("a\nb", like: "a\r\nb\r\n") == "a\r\nb\r\n")
        #expect(stored("a\nb", like: "a\nb\n") == "a\nb\n")
        #expect(stored("a\nb\n\n\n", like: "a\r\nb") == "a\r\nb\r\n")
    }

    @Test func theFinalNewlineOfANewNoteIsOne() {
        #expect(stored("a\nb", like: nil) == "a\nb\n")
    }

    @Test func anEmptyTextKeepsTheBOM() {
        #expect(stored("", like: "\u{FEFF}a\r\n") == "\u{FEFF}")
    }

    @Test func aFileThatIsNotUTF8IsKeptByBytes() {
        // Another editor's file is compared by bytes, so no decoding is needed to see its endings.
        let original = Data([0xEF, 0xBB, 0xBF, 0x61, 0xFF, 0x0D, 0x0A])
        #expect(NoteText.stored("a\n", like: original) == Data([0xEF, 0xBB, 0xBF, 0x61, 0x0D, 0x0A]))
    }

    @Test func aBigRewriteOfAMixedNoteTakesTheEndingsByPosition() {
        // 20 000 lines, a third of them LF and the rest CRLF, all rewritten: no diff is made (it would take too much
        // memory), the lines are paired by position and take the endings of the old ones.
        let count = 20_000
        let old = (0..<count).map { "old \($0)" + ($0 % 3 == 0 ? "\n" : "\r\n") }.joined()
        let new = (0..<count).map { "new \($0)\n" }.joined()
        let result = stored(new, like: old)
        let expected = (0..<count).map { (index: Int) -> String in
            let ending = index % 3 == 0 ? "\n" : "\r\n"
            return "new \(index)" + ending
        }.joined()
        #expect(result == expected)
    }

    @Test func unchangedLinesOfABigMixedNoteKeepTheirEndingsWhenTheEndsAreEdited() {
        // 6 000 lines (over the size that a diff is made for), a third of them LF: the first and the last line are
        // edited in one write, every other line keeps its own ending.
        let count = 6_000
        func ending(_ index: Int) -> String { index % 3 == 0 ? "\n" : "\r\n" }
        let old = (0..<count).map { "line \($0)" + ending($0) }.joined()
        var lines = (0..<count).map { "line \($0)" }
        lines[0] = "first, edited"
        lines[count - 1] = "last, edited"
        let result = stored(lines.joined(separator: "\n"), like: old)
        let expected = lines.enumerated().map { $0.element + ending($0.offset) }.joined()
        #expect(result == expected)
    }

    @Test func aTextWithNothingToMatchOnOneSideIsNotDiffed() {
        let count = 50_000
        let old = (0..<count).map { "old \($0)" + ($0 % 2 == 0 ? "\n" : "\r\n") }.joined()
        #expect(stored("", like: old) == "")
        #expect(stored("x", like: "") == "x\n")
    }

    // MARK: - Line endings helpers

    @Test func theDominantEndingOfATextFollowsTheSameRuleEverywhere() {
        #expect(NoteText.dominantLineEnding(of: "a\r\nb\r\nc\n") == "\r\n")
        #expect(NoteText.dominantLineEnding(of: "a\nb\nc\r\n") == "\n")
        #expect(NoteText.dominantLineEnding(of: "a\r\nb\nc") == "\r\n")  // a tie: the first one
        #expect(NoteText.dominantLineEnding(of: "a\nb\r\nc") == "\n")
        #expect(NoteText.dominantLineEnding(of: "a\rb\rc\n") == "\r")
        #expect(NoteText.dominantLineEnding(of: "no ending") == "\n")
    }

    @Test func textForAnEditorHasLineFeedsOnly() {
        #expect(NoteText.withLineFeeds("a\r\nb\rc\nd") == "a\nb\nc\nd")
        #expect(NoteText.withLineFeeds("\u{FEFF}a\r\n") == "a\n")
        #expect(NoteText.withLineFeeds("a\n\n") == "a\n\n")
        #expect(NoteText.withLineFeeds("") == "")
    }

    // MARK: - The writes of the vault

    @Test func writeNoteKeepsTheFormOfAnExistingNote() throws {
        try withVault { vault, folder in
            try folder.writeData("a.md", Data("\u{FEFF}one\r\ntwo\r\n".utf8))
            let written = try vault.writeNote("one\ntwo\nthree\n", to: "a.md")
            #expect(written == "one\ntwo\nthree\n")
            let after = try folder.read("a.md")
            #expect(after == Data("\u{FEFF}one\r\ntwo\r\nthree\r\n".utf8))
        }
    }

    @Test func writeNoteCreatesANewNotePlain() throws {
        try withVault { vault, folder in
            try vault.writeNote("\u{FEFF}one\r\ntwo", to: "new.md")
            let value1 = try folder.read("new.md")
            #expect(value1 == Data("one\ntwo\n".utf8))
        }
    }

    @Test func aNoteRecreatedAfterItWasRemovedIsPlain() throws {
        try withVault { vault, folder in
            try vault.writeNote("one\r\n", to: "gone.md", ifUnchangedFrom: "one\r\n")
            let value2 = try folder.read("gone.md")
            #expect(value2 == Data("one\n".utf8))
        }
    }

    @Test func replaceNoteKeepingFormKeepsTheFormAndChecksTheContent() throws {
        try withVault { vault, folder in
            try folder.writeData("a.md", Data("\u{FEFF}one\r\ntwo\r\n".utf8))
            try vault.replaceNoteKeepingForm("one\nTWO\n", at: "a.md", ifUnchangedFrom: "one\r\ntwo\r\n")
            let value3 = try folder.read("a.md")
            #expect(value3 == Data("\u{FEFF}one\r\nTWO\r\n".utf8))
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.replaceNoteKeepingForm("x\n", at: "a.md", ifUnchangedFrom: "something else\n")
            }
            let value4 = try folder.read("a.md")
            #expect(value4 == Data("\u{FEFF}one\r\nTWO\r\n".utf8))
        }
    }

    @Test func theFormComesFromTheFileThatIsReplaced() throws {
        // The file was rewritten as CRLF by another program after the editor read it: the content is the same
        // (normalized), so the save goes through and keeps what is on the disk now.
        try withVault { vault, folder in
            try folder.writeData("a.md", Data("one\r\ntwo\r\n".utf8))
            try vault.replaceNoteKeepingForm("one\ntwo\nthree\n", at: "a.md", ifUnchangedFrom: "one\ntwo\n")
            let value5 = try folder.read("a.md")
            #expect(value5 == Data("one\r\ntwo\r\nthree\r\n".utf8))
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
