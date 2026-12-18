import Foundation
import Testing

@testable import EditorKit

/// The directive lines of tables (docs/22, "Editor"): the same rules as the preview, the blocks and the hints.
@Suite struct TableDirectiveTests {
    private func problems(_ line: String) -> [TableDirectiveProblem?] {
        TableDirectiveLine.analyze(line).map(\.problem)
    }

    // MARK: Items

    @Test func validItemsHaveNoProblem() {
        #expect(problems("money(CZK, 0), sum, sort 1:desc, width(2)") == [nil, nil, nil, nil])
        #expect(problems("number(raw)") == [nil])
        #expect(problems("DATE, Min") == [nil, nil])
        #expect(problems("sort 2") == [nil])
    }

    @Test func noDirectivesAreNotItems() {
        #expect(TableDirectiveLine.analyze("-").isEmpty)
        #expect(TableDirectiveLine.analyze("  ").isEmpty)
        #expect(TableDirectiveLine.analyze("date,").count == 1)
    }

    @Test func unknownAndInvalidItems() {
        #expect(problems("bold, date") == [.unknown, nil])
        #expect(problems("money(KČ)") == [.invalidArgument])
        #expect(problems("number(x), number(2)") == [.invalidArgument, nil])
        #expect(problems("width(0), width(x)") == [.invalidArgument, .invalidArgument])
        #expect(problems("date(1)") == [.invalidArgument])
        #expect(problems("sort") == [.invalidArgument])
    }

    @Test func theFirstOfAKindCounts() {
        #expect(problems("date, number") == [nil, .duplicate])
        #expect(problems("sort 1, sort 2:desc") == [nil, .duplicate])
        #expect(problems("sum, avg") == [.unusable, .duplicate])
        #expect(problems("width(1), width(2)") == [nil, .duplicate])
        // An invalid item does not use up its kind: the next valid one counts.
        #expect(problems("number(x), number") == [.invalidArgument, nil])
    }

    @Test func summariesAreJudgedByTheColumnType() {
        #expect(problems("date, sum") == [nil, .unusable])
        #expect(problems("date, min") == [nil, nil])
        #expect(problems("sum") == [.unusable])
        #expect(problems("count") == [nil])
        #expect(problems("bool, max") == [nil, .unusable])
        #expect(problems("percent, avg") == [nil, nil])
    }

    @Test func commasInParenthesesDoNotSplit() {
        let items = TableDirectiveLine.analyze("money(CZK, 2), sum")
        #expect(items.map(\.range) == [NSRange(location: 0, length: 13), NSRange(location: 15, length: 3)])
    }

    // MARK: Blocks

    private let note = """
        Úvod

        <!-- table
        -
        date
        money(CZK), sum
        -->
        | Název | Datum | Cena |
        |---|---|---|
        | a | 2026-12-01 | 1 |
        """

    private typealias Embed = (String) -> [String]?

    private func blocks(_ text: String, at needle: String? = nil, embed: Embed? = nil) -> [TableDirectiveBlock] {
        let string = text as NSString
        let range = needle.map { string.range(of: $0) } ?? NSRange(location: 0, length: string.length)
        return TableDirectiveBlock.blocks(in: string, overlapping: range, embedHeader: embed).filter(\.isActive)
    }

    @Test func hintsAreTheNamesOfTheColumns() {
        let found = blocks(note)
        #expect(found.count == 1)
        #expect(found[0].lines.map(\.hint) == [.column("Název"), .column("Datum"), .column("Cena")])
        let text = note as NSString
        #expect(text.substring(with: found[0].lines[2].range) == "money(CZK), sum")
    }

    @Test func aLineBeyondTheColumnsHasNoColumn() {
        let text = "<!-- table\n-\ndate\nbool\n-->\n| A | B |\n|---|---|\n"
        #expect(blocks(text)[0].lines.map(\.hint) == [.column("A"), .column("B"), .missing])
    }

    @Test func aCommentThatIsNotAboveATableIsOrdinary() {
        #expect(blocks("<!-- table\ndate\n-->\n\n| A |\n|---|\n").isEmpty)
        #expect(blocks("<!-- table\ndate\n-->\ntext\n").isEmpty)
        #expect(blocks("<!-- poznámka\ndate\n-->\n| A |\n|---|\n").isEmpty)
    }

    @Test func theBlockIsFoundFromAnyLineOfIt() {
        for needle in ["date\n", "-->", "| Název", "|---|---|---|"] {
            #expect(blocks(note, at: needle).count == 1, "\(needle)")
        }
        #expect(blocks(note, at: "Úvod").isEmpty)
    }

    @Test func aCommentInACodeBlockIsText() {
        let text = "```\n<!-- table\ndate\n-->\n| A |\n|---|\n```\n"
        let string = text as NSString
        let found = TableDirectiveBlock.blocks(
            in: string, overlapping: NSRange(location: 0, length: string.length), isCode: { _ in true })
        #expect(found.filter(\.isActive).isEmpty)
    }

    @Test func anEmbeddedCSVTakesTheNamesFromTheFile() {
        let text = "<!-- table decimal: ,\n-\nnumber\n-->\n![[data/prodeje.csv]]\n"
        let found = blocks(text, embed: { $0 == "data/prodeje.csv" ? ["Název", "Počet"] : nil })
        #expect(found[0].lines.map(\.hint) == [.column("Název"), .column("Počet")])
        #expect(blocks(text, embed: { _ in nil })[0].lines.map(\.hint) == [.none, .none])
        let link = "<!-- table\ndate\n-->\n![](data/a.CSV)\n"
        #expect(blocks(link, embed: { _ in ["X"] })[0].lines.map(\.hint) == [.column("X")])
    }

    @Test func aCaptionAboveTheHeaderIsSkipped() {
        let text = "<!-- table\ndate\n-->\n[Popis]\n| A | B |\n|---|---|\n"
        #expect(blocks(text)[0].lines.map(\.hint) == [.column("A")])
        #expect(blocks(text, at: "|---|").count == 1)
    }

    @Test func aBlockInABlockquoteIsFound() {
        let text = "> <!-- table\n> -\n> date\n> -->\n> | A | B |\n> |---|---|\n"
        let found = blocks(text)
        #expect(found.count == 1)
        #expect(found[0].lines.map(\.hint) == [.column("A"), .column("B")])
        #expect((text as NSString).substring(with: found[0].lines[1].range) == "date")
    }

    @Test func aHeadingWithAnUnderlineIsNoTable() {
        let text = "<!-- table\ndate\n-->\nNadpis\n---\n"
        #expect(blocks(text).isEmpty)
        let string = text as NSString
        let all = TableDirectiveBlock.blocks(in: string, overlapping: NSRange(location: 0, length: string.length))
        #expect(all.count == 1 && !all[0].isActive)
    }

    @Test func headerNamesKeepEscapedPipes() {
        let text = "<!-- table\ndate\n-->\n| a \\| b | c |\n|---|---|\n"
        #expect(blocks(text)[0].lines.map(\.hint) == [.column("a | b")])
    }
}
