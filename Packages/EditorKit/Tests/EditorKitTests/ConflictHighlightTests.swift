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

    @Test func aPlainTextHasNoConflicts() {
        let (storage, controller) = makeHighlighted(conflict)
        controller.isPlainText = true
        #expect(controller.conflicts.isEmpty)
        #expect(background(storage, "moje") == nil)
    }
}
#endif
