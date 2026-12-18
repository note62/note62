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

    @Test func anEmbeddedCSVFileGivesTheNamesFromItsHeader() {
        let text = "<!-- table\ndate\nbold\n-->\n![[data/a.csv]]\n"
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        controller.embeddedTableHeader = { target, _ in target == "data/a.csv" ? ["Název", "Datum"] : nil }
        controller.load(text)
        controller.styleAllNow()
        #expect(hint(storage, "date") == "←  Název")
        #expect(hint(storage, "bold") == "←  Datum")
        #expect(underlined(storage, "bold"))
        #expect(storage.string == text)
    }

    // MARK: CSV file

    private let file = "# table\n# date, bold\n# money(CZK), sum\nNázev;Cena\n1;2\n"

    private func highlightedCSV(_ text: String) -> (NSTextStorage, HighlightController) {
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        controller.isPlainText = true
        controller.isCSV = true
        controller.load(text)
        controller.styleAllNow()
        return (storage, controller)
    }

    @Test func theLinesOfACSVFileGetHintsAndMarks() {
        let (storage, _) = highlightedCSV(file)
        #expect(hint(storage, "date, bold") == "←  Název")
        #expect(hint(storage, "money") == "←  Cena")
        #expect(hint(storage, "Název;Cena") == nil)
        #expect(underlined(storage, "bold"))
        #expect(!underlined(storage, "date,"))
        #expect(storage.string == file)
    }

    @Test func editingTheHeaderOfACSVFileChangesTheHint() {
        let (storage, _) = highlightedCSV(file)
        let range = (storage.string as NSString).range(of: "Název")
        storage.replaceCharacters(in: range, with: "Jméno")
        #expect(hint(storage, "date, bold") == "←  Jméno")
    }

    @Test func removingTheMarkerTakesTheMarksAway() {
        let (storage, _) = highlightedCSV(file)
        storage.replaceCharacters(in: NSRange(location: 0, length: 7), with: "Jiný")
        #expect(hint(storage, "date, bold") == nil)
        #expect(!underlined(storage, "bold"))
    }

    @Test func aLongerFirstLineTakesTheMarksAwayToo() {
        let (storage, _) = highlightedCSV(file)
        storage.replaceCharacters(in: NSRange(location: 0, length: 7), with: "Obyčejný první řádek souboru")
        #expect(hint(storage, "date, bold") == nil)
        #expect(hint(storage, "money") == nil)
        #expect(!underlined(storage, "bold"))
    }

    @Test func aCSVFileWithoutDirectivesIsLeftAlone() {
        let (storage, _) = highlightedCSV("Název;Cena\n1;2\n")
        #expect(hint(storage, "Název") == nil)
    }

    @Test func aCommentInCodeIsLeftAlone() {
        let (storage, _) = makeHighlighted("```\n<!-- table\ndate\n-->\n| A |\n|---|\n```\n")
        #expect(hint(storage, "date") == nil)
    }
}
#endif
