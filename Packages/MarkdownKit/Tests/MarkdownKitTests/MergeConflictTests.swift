import Foundation
import Testing

@testable import MarkdownKit

@Suite struct MergeConflictTests {
    private func slice(_ text: String, _ range: Range<Int>) -> String {
        let units = Array(text.utf16)
        return String(decoding: units[range], as: UTF16.self)
    }

    @Test func findsOneConflictWithItsParts() throws {
        let text = "# Nadpis\n<<<<<<< HEAD\nmoje\n=======\njejich\n>>>>>>> větev\nkonec\n"
        let conflicts = ConflictMarkers.scan(text)
        #expect(conflicts.count == 1)
        let conflict = conflicts[0]
        #expect(conflict.line == 1)
        #expect(slice(text, conflict.openMarker) == "<<<<<<< HEAD")
        #expect(slice(text, conflict.separator) == "=======")
        #expect(slice(text, conflict.closeMarker) == ">>>>>>> větev")
        #expect(slice(text, conflict.ours) == "moje\n")
        #expect(slice(text, conflict.theirs) == "jejich\n")
        #expect(conflict.base == nil)
    }

    @Test func findsDiff3Base() throws {
        let text = "<<<<<<< ours\na\n||||||| base\nb\n=======\nc\n>>>>>>> theirs"
        let conflict = try #require(ConflictMarkers.scan(text).first)
        #expect(slice(text, conflict.ours) == "a\n")
        #expect(slice(text, try #require(conflict.base)) == "b\n")
        #expect(slice(text, conflict.theirs) == "c\n")
        #expect(slice(text, try #require(conflict.baseMarker)) == "||||||| base")
    }

    @Test func findsSeveralConflicts() {
        let text = "<<<<<<< a\n1\n=======\n2\n>>>>>>> b\ntext\n<<<<<<< a\n3\n=======\n4\n>>>>>>> b\n"
        let conflicts = ConflictMarkers.scan(text)
        #expect(conflicts.map(\.line) == [0, 6])
        #expect(conflicts[0].shape == conflicts[1].shape)
    }

    @Test func emptySidesHaveEmptyRanges() throws {
        let text = "<<<<<<< a\n=======\n>>>>>>> b\n"
        let conflict = try #require(ConflictMarkers.scan(text).first)
        #expect(conflict.ours.isEmpty)
        #expect(conflict.theirs.isEmpty)
    }

    @Test func handlesCRLF() throws {
        let text = "<<<<<<< HEAD\r\nmoje\r\n=======\r\njejich\r\n>>>>>>> b\r\n"
        let conflict = try #require(ConflictMarkers.scan(text).first)
        #expect(slice(text, conflict.openMarker) == "<<<<<<< HEAD")
        #expect(slice(text, conflict.separator) == "=======")
        #expect(slice(text, conflict.ours) == "moje\r\n")
        #expect(slice(text, conflict.closeMarker) == ">>>>>>> b")
    }

    @Test func ignoresMarkersInCodeBlocks() {
        let text = "```\n<<<<<<< HEAD\na\n=======\nb\n>>>>>>> x\n```\n"
        #expect(ConflictMarkers.scan(text).isEmpty)
        let tilde = "~~~diff\n<<<<<<< HEAD\na\n=======\nb\n>>>>>>> x\n~~~\n"
        #expect(ConflictMarkers.scan(tilde).isEmpty)
    }

    @Test func ignoresMarkersInFrontmatterMathAndComments() {
        #expect(ConflictMarkers.scan("---\nk: v\n<<<<<<< a\n=======\n>>>>>>> b\n---\ntext\n").isEmpty)
        #expect(ConflictMarkers.scan("$$\n<<<<<<< a\n=======\n>>>>>>> b\n$$\n").isEmpty)
        #expect(ConflictMarkers.scan("%%\n<<<<<<< a\n=======\n>>>>>>> b\n%%\n").isEmpty)
    }

    @Test func findsConflictAfterACodeBlock() {
        let text = "```\ncode\n```\n<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n"
        #expect(ConflictMarkers.scan(text).map(\.line) == [3])
    }

    @Test func ignoresIncompleteConflicts() {
        #expect(ConflictMarkers.scan("<<<<<<< a\nx\n").isEmpty)
        #expect(ConflictMarkers.scan("<<<<<<< a\nx\n=======\ny\n").isEmpty)
        #expect(ConflictMarkers.scan("x\n=======\ny\n>>>>>>> b\n").isEmpty)
        #expect(ConflictMarkers.scan("=======\n").isEmpty)
    }

    @Test func aNewOpenMarkerAbandonsTheOpenConflict() {
        let text = "<<<<<<< a\nx\n<<<<<<< b\ny\n=======\nz\n>>>>>>> c\n"
        let conflicts = ConflictMarkers.scan(text)
        #expect(conflicts.map(\.line) == [2])
    }

    @Test func markersMustBeAtTheStartOfTheLineWithTheExactLength() {
        #expect(ConflictMarkers.scan(" <<<<<<< a\n=======\n>>>>>>> b\n").isEmpty)
        #expect(ConflictMarkers.scan("<<<<<<<a\n=======\n>>>>>>> b\n").isEmpty)
        #expect(ConflictMarkers.scan("<<<<<< a\n=======\n>>>>>>> b\n").isEmpty)
        #expect(ConflictMarkers.scan("<<<<<<< a\n======== \n>>>>>>> b\n").isEmpty)
        #expect(ConflictMarkers.scan("<<<<<<< a\n=======\n>>>>>>>> b\n").isEmpty)
        #expect(ConflictMarkers.scan("<<<<<<<\n=======\n>>>>>>>\n").count == 1)
    }

    @Test func offsetsAreUTF16() throws {
        let text = "😀 žluťoučký\n<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n"
        let conflict = try #require(ConflictMarkers.scan(text).first)
        #expect(slice(text, conflict.openMarker) == "<<<<<<< a")
        #expect(slice(text, conflict.theirs) == "y\n")
    }

    @Test func analyzeAsksOnlyAboutMarkerLines() {
        var asked: [Int] = []
        let text = "text\n<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n"
        let scan = ConflictMarkers.analyze(text) { offset in
            asked.append(offset)
            return false
        }
        #expect(scan.hasMarkerLines)
        #expect(scan.conflicts.count == 1)
        #expect(asked == [5, 17, 27])
        let none = ConflictMarkers.analyze("nic\n") { _ in
            Issue.record("asked about a text without marker lines")
            return false
        }
        #expect(!none.hasMarkerLines)
    }

    @Test func markerLinesInCodeAreReportedAsLinesButGiveNoConflict() {
        let text = "```\n<<<<<<< a\n=======\n>>>>>>> b\n```\n"
        let scan = ConflictMarkers.analyze(text) { _ in true }
        #expect(scan.hasMarkerLines)
        #expect(scan.conflicts.isEmpty)
    }

    @Test func plainTextHasNone() {
        #expect(ConflictMarkers.scan("").isEmpty)
        #expect(ConflictMarkers.scan("Normální poznámka\n\n- [ ] úkol\n").isEmpty)
    }
}
