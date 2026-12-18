#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

/// The hints and the marks of the directive lines in the editor (docs/22, "Editor").
@MainActor @Suite struct TableDirectiveHighlightTests {
    private let note =
        "# Nadpis\n\n<!-- table\n-\ndate, bold, sum\n-->\n| Název | Datum |\n|---|---|\n| a | 2026-12-01 |\n"

    private func hint(_ storage: NSTextStorage, _ needle: String) -> String? {
        let range = (storage.string as NSString).range(of: needle)
        return storage.attribute(.editorTableHint, at: range.location, effectiveRange: nil) as? String
    }

    private func underlined(_ storage: NSTextStorage, _ needle: String) -> Bool {
        let range = (storage.string as NSString).range(of: needle)
        return storage.attribute(.underlineStyle, at: range.location, effectiveRange: nil) != nil
    }

    @Test func linesGetTheNameOfTheirColumn() {
        let (storage, _) = makeHighlighted(note)
        #expect(hint(storage, "date, bold") == "←  Datum")
        #expect(hint(storage, "-\ndate") == "←  Název")
        #expect(hint(storage, "# Nadpis") == nil)
        #expect(hint(storage, "| a |") == nil)
    }

    @Test func theTextOfTheNoteIsNotChanged() {
        let (storage, _) = makeHighlighted(note)
        #expect(storage.string == note)
    }

    @Test func unusedItemsAreMarked() {
        let (storage, _) = makeHighlighted(note)
        #expect(underlined(storage, "bold"))
        #expect(underlined(storage, "sum"))
        #expect(!underlined(storage, "date,"))
    }

    @Test func editingTheHeaderChangesTheHint() {
        let (storage, _) = makeHighlighted(note)
        let range = (storage.string as NSString).range(of: "Datum")
        storage.replaceCharacters(in: range, with: "Termín")
        #expect(hint(storage, "date, bold") == "←  Termín")
    }

    @Test func editingALineMarksItAgain() {
        let (storage, _) = makeHighlighted(note)
        let range = (storage.string as NSString).range(of: "bold")
        storage.replaceCharacters(in: range, with: "sort 1")
        #expect(!underlined(storage, "sort 1"))
    }

    @Test func breakingTheTableTakesTheMarksAway() {
        let (storage, _) = makeHighlighted(note)
        let range = (storage.string as NSString).range(of: "|---|---|")
        storage.replaceCharacters(in: range, with: "nic")
        #expect(hint(storage, "date, bold") == nil)
        #expect(!underlined(storage, "bold"))
    }

    @Test func aCaptionedTableGetsHints() {
        let (storage, _) = makeHighlighted("<!-- table\ndate\n-->\n[Popis]\n| A | B |\n|---|---|\n")
        #expect(hint(storage, "date") == "←  A")
    }

    @Test func aCommentInCodeIsLeftAlone() {
        let (storage, _) = makeHighlighted("```\n<!-- table\ndate\n-->\n| A |\n|---|\n```\n")
        #expect(hint(storage, "date") == nil)
    }
}
#endif
