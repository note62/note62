#if canImport(AppKit)
import AppKit
import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

/// The conflict markers Git leaves in a note, drawn in the editor (docs/03).
@MainActor @Suite struct ConflictHighlightTests {
    private let conflict = "# Nadpis\n<<<<<<< HEAD\nmoje\n=======\njejich\n>>>>>>> větev\nkonec\n"

    private func color(_ storage: NSTextStorage, _ needle: String) -> NSColor? {
        let range = (storage.string as NSString).range(of: needle)
        return storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    private func background(_ storage: NSTextStorage, _ needle: String) -> NSColor? {
        let range = (storage.string as NSString).range(of: needle)
        return storage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    private func expected(_ role: ColorRole) -> NSColor? { makeStyle().color(role) }

    @Test func plannerGivesMarkersAndSides() {
        let text = "<<<<<<< a\nx\n||||||| b\ny\n=======\nz\n>>>>>>> c\n"
        let runs = ConflictStylePlanner.runs(for: ConflictMarkers.scan(text), in: 0..<text.utf16.count)
        #expect(
            runs.map(\.style) == [
                .conflictMarker, .conflictOurs, .conflictMarker, .conflictBase, .conflictMarker, .conflictTheirs,
                .conflictMarker,
            ])
    }

    @Test func plannerClipsToTheRange() {
        let text = "<<<<<<< a\nx\n=======\nz\n>>>>>>> c\n"
        let runs = ConflictStylePlanner.runs(for: ConflictMarkers.scan(text), in: 10..<12)
        #expect(runs.count == 1)
        #expect(runs[0].range == 10..<12)
        #expect(ConflictStylePlanner.runs(for: ConflictMarkers.scan(text), in: 100..<120).isEmpty)
    }

    @Test func markersAndSidesAreStyled() {
        let (storage, _) = makeHighlighted(conflict)
        #expect(color(storage, "<<<<<<< HEAD") == expected(.syntaxKeyword))
        #expect(color(storage, ">>>>>>> větev") == expected(.syntaxKeyword))
        #expect(background(storage, "moje") == expected(.highlightBG))
        #expect(background(storage, "jejich") == expected(.tagBG))
        #expect(background(storage, "# Nadpis") == nil)
        #expect(background(storage, "konec") == nil)
    }

    @Test func markersInACodeBlockAreNotStyled() {
        let (storage, _) = makeHighlighted("```\n<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n```\n")
        #expect(color(storage, "<<<<<<< a") != expected(.syntaxKeyword))
        #expect(background(storage, "x") == nil)
    }

    @Test func resolvingTheConflictByEditingRemovesTheStyles() {
        let (storage, controller) = makeHighlighted(conflict)
        let marker = (storage.string as NSString).range(of: "=======\n")
        storage.replaceCharacters(in: marker, with: "")
        controller.styleAllNow()
        // The separator is gone, so the conflict is incomplete: nothing is drawn.
        #expect(controller.conflicts.isEmpty)
        #expect(background(storage, "moje") == nil)
        #expect(background(storage, "jejich") == nil)
        #expect(color(storage, "<<<<<<< HEAD") != expected(.syntaxKeyword))
    }

    @Test func typingTheLastMarkerDrawsTheConflict() {
        let (storage, controller) = makeHighlighted("<<<<<<< a\nx\n=======\ny\n>>>>>>\nkonec\n")
        #expect(controller.conflicts.isEmpty)
        let end = (storage.string as NSString).range(of: "\nkonec").location
        storage.replaceCharacters(in: NSRange(location: end, length: 0), with: ">")
        controller.styleAllNow()
        #expect(controller.conflicts.count == 1)
        #expect(background(storage, "x") == expected(.highlightBG))
    }

    @Test func anEditAboveTheConflictKeepsItDrawn() {
        let (storage, controller) = makeHighlighted(conflict)
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "Úvod\n\n")
        controller.styleAllNow()
        #expect(controller.conflicts.count == 1)
        let (fresh, _) = makeHighlighted(storage.string)
        #expect(firstDifference(storage, fresh) == nil)
    }

    @Test func changingTheFenceBringsTheMarkersOut() {
        let (storage, controller) = makeHighlighted("```\n<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n```\n")
        #expect(controller.conflicts.isEmpty)
        storage.replaceCharacters(in: NSRange(location: 0, length: 3), with: "txt")
        controller.styleAllNow()
        #expect(controller.conflicts.count == 1)
        #expect(background(storage, "x\n=") == expected(.highlightBG))
        let (fresh, _) = makeHighlighted(storage.string)
        #expect(firstDifference(storage, fresh) == nil)
    }

    @Test func aLongRecomputeDefersTheScanInsteadOfForcingIt() async {
        let filler = (0..<1500).map { "řádek \($0)\n" }.joined()
        let (storage, controller) = makeHighlighted(
            filler + "```\n<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n```\n" + filler)
        #expect(controller.conflicts.isEmpty)
        controller.recordsTimings = true
        // An opening fence at the top turns every fence below it the other way round.
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "```\n")
        #expect(controller.syntax.needsRecompute)
        #expect(controller.conflictScanPending)
        #expect(controller.conflicts.isEmpty)
        #expect(await waitUntilStyled(controller))
        #expect(!controller.conflictScanPending)
        #expect(controller.conflicts.count == 1)
        let (fresh, _) = makeHighlighted(storage.string)
        #expect(firstDifference(storage, fresh) == nil)
    }

    @Test func removingOneOfTwoLookAlikeConflictsClearsIt() {
        let block = "<<<<<<< a\nx\n=======\ny\n>>>>>>> b\n"
        let (storage, controller) = makeHighlighted(block + "\n" + block)
        #expect(controller.conflicts.count == 2)
        storage.replaceCharacters(in: NSRange(location: 0, length: 10), with: "")
        controller.styleAllNow()
        #expect(controller.conflicts.count == 1)
        #expect(background(storage, "x") == nil)
        let (fresh, _) = makeHighlighted(storage.string)
        #expect(firstDifference(storage, fresh) == nil)
    }

    @Test func theLinesOfTheConflictsAreReported() {
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        var reported: [[Int]] = []
        controller.onConflictsChange = { reported.append($0.map(\.line)) }
        controller.load(conflict)
        controller.load("nic\n")
        #expect(reported == [[1], []])
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "<<<<<<< a\n=======\n>>>>>>> b\n")
        controller.styleAllNow()
        #expect(reported.last == [0])
        // The label of the marker changed, not the lines: nobody needs to hear of it.
        let count = reported.count
        storage.replaceCharacters(in: NSRange(location: 9, length: 0), with: "b")
        controller.styleAllNow()
        #expect(reported.count == count)
    }

    @Test func aPlainTextHasNoConflicts() {
        let (storage, controller) = makeHighlighted(conflict)
        controller.isPlainText = true
        #expect(controller.conflicts.isEmpty)
        #expect(background(storage, "moje") == nil)
    }
}
#endif
