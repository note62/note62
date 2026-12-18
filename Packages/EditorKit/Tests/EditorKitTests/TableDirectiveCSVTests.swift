import Foundation
import Testing

@testable import EditorKit

/// The `#` lines of a CSV file and the suggestions on directive lines (docs/22, "Editor").
@Suite struct TableDirectiveCSVTests {
    private let file = "# table decimal: ,\n# -\n# date\n#money(CZK), sum\nNázev;Datum;Cena\nŠroub;2026-12-01;1\n"

    private func csv(_ text: String) -> TableDirectiveBlock? { TableDirectiveBlock.csv(in: text as NSString) }

    // MARK: Block

    @Test func theLinesAreTheDirectivesWithTheNamesOfTheHeader() throws {
        let block = try #require(csv(file))
        #expect(block.lines.map(\.hint) == [.column("Název"), .column("Datum"), .column("Cena")])
        let text = file as NSString
        #expect(block.lines.map { text.substring(with: $0.range) } == ["-", "date", "money(CZK), sum"])
        #expect(text.substring(with: block.range).hasSuffix("sum"))
    }

    @Test func aFileWithoutTheMarkerHasNoDirectives() {
        #expect(csv("#,Název\n1,a\n") == nil)
        #expect(csv("# table name,Cena\n1,2\n") == nil)
        #expect(csv("Název,Cena\n# table\n") == nil)
        #expect(csv("") == nil)
    }

    @Test func theMarkerIsFoundWithABOMAndInAnyCase() {
        #expect(csv("\u{FEFF}# TABLE\n# date\nA\n") != nil)
        #expect(csv("#table\n#date\nA\n") != nil)
    }

    @Test func aLineBeyondTheColumnsHasNoColumn() throws {
        let block = try #require(csv("# table\n# date\n# bool\nA\n"))
        #expect(block.lines.map(\.hint) == [.column("A"), .missing])
    }

    @Test func theHeaderIsReadWithQuotesAndTheDelimiterOfTheFile() throws {
        let block = try #require(csv("# table\n# date\n# bool\n\n\"Jméno; příjmení\",\"Řekl \"\"ahoj\"\"\"\n1,2\n"))
        #expect(block.lines.map(\.hint) == [.column("Jméno; příjmení"), .column("Řekl \"ahoj\"")])
        let semicolon = try #require(csv("# table\n# date\nA,b;C;D\n"))
        #expect(semicolon.lines.map(\.hint) == [.column("A,b")])
    }

    @Test func withoutAHeaderThereAreNoHints() throws {
        let block = try #require(csv("# table\n# date\n"))
        #expect(block.lines.map(\.hint) == [.none])
    }

    // MARK: Suggestions

    private func suggest(_ text: String, caretAfter needle: String, isCSV: Bool = false) -> [String]? {
        let string = text as NSString
        let caret = NSMaxRange(string.range(of: needle))
        guard let context = TableDirectiveCompletion.context(in: string, caret: caret, isCSV: isCSV) else { return nil }
        return TableDirectiveCompletion.suggestions(in: string, context: context, isCSV: isCSV).map(\.insertText)
    }

    private let note = "<!-- table\n-\ndate, s\nnu\n-->\n| A | B | C |\n|---|---|---|\n"

    @Test func typesAreSuggestedByTheirStart() {
        #expect(suggest(note, caretAfter: "\nnu") == ["number", "number(2)"])
        #expect(suggest(note, caretAfter: "\nnu") != nil)
    }

    @Test func aSummaryIsOnlyOfferedForAColumnItMeansSomethingFor() {
        // A date: `min` and `max`, not `sum`; `s` offers `sort` only.
        #expect(suggest(note, caretAfter: "date, s") == ["sort 1", "sort 1:asc", "sort 1:desc"])
        let numbers = "<!-- table\nnumber, s\n-->\n| A |\n|---|\n"
        #expect(suggest(numbers, caretAfter: "number, s") == ["sort 1", "sort 1:asc", "sort 1:desc", "sum"])
    }

    @Test func aKindThatIsUsedIsNotOffered() {
        let used = "<!-- table\nnumber, sum, sort 1, wi\n-->\n| A |\n|---|\n"
        #expect(suggest(used, caretAfter: "wi") == ["width(120)"])
        let both = "<!-- table\nnumber, sum, a\n-->\n| A |\n|---|\n"
        #expect(suggest(both, caretAfter: "sum, a") == [])
    }

    @Test func nothingIsSuggestedOutsideADirectiveLine() {
        #expect(suggest(note, caretAfter: "| A") == nil)
        #expect(suggest("sum\n", caretAfter: "su") == nil)
        #expect(suggest(note, caretAfter: "<!-- tab") == nil)
    }

    @Test func theItemThatIsTypedIsReplacedWhole() throws {
        let text = "<!-- table\nnum, sum\n-->\n| A |\n|---|\n" as NSString
        let caret = NSMaxRange(text.range(of: "nu"))
        let context = try #require(TableDirectiveCompletion.context(in: text, caret: caret, isCSV: false))
        #expect(text.substring(with: context.range) == "num")
        #expect(context.query == "nu")
    }

    @Test func theLinesOfACSVFileHaveSuggestions() {
        let text = "# table\n# date\n# num\nA;B\n"
        #expect(suggest(text, caretAfter: "# num", isCSV: true) == ["number", "number(2)"])
        #expect(suggest(text, caretAfter: "A;", isCSV: true) == nil)
        // Without the flag a `#` line is no directive.
        #expect(suggest(text, caretAfter: "# num", isCSV: false) == nil)
    }
}
