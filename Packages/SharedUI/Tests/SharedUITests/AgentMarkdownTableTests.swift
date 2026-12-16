import Foundation
import Testing

@testable import SharedUI

/// Tables in the answer of the agent (docs/08): a header and a delimiter row make a table, a prefix of one stays sensible.
@Suite struct AgentMarkdownTableTests {
    private func table(_ block: AgentMarkdownBlock?) -> AgentMarkdownTable? {
        if case .table(let table) = block { return table }
        return nil
    }

    @Test func aTableHasHeaderAlignmentsAndRows() throws {
        let text = "| | Částka |\n|---|---:|\n| Nájem | 12 000 |\n| Energie | 3 400 |"
        let blocks = AgentMarkdown.blocks(text)
        #expect(blocks.count == 1)
        let result = try #require(table(blocks.first))
        #expect(result.header == ["", "Částka"])
        #expect(result.alignments == [.leading, .trailing])
        #expect(result.rows == [["Nájem", "12 000"], ["Energie", "3 400"]])
    }

    @Test func alignmentsComeFromTheDelimiterRow() throws {
        let result = try #require(table(AgentMarkdown.blocks("a|b|c|d\n:--|:-:|--:|---\n1|2|3|4").first))
        #expect(result.alignments == [.leading, .center, .trailing, .leading])
    }

    @Test func cellsKeepInlineMarkdownAndEscapedPipes() throws {
        let result = try #require(
            table(AgentMarkdown.blocks("| **A** | B |\n|--|--|\n| `x` [l](u) | a \\| b |").first))
        #expect(result.header == ["**A**", "B"])
        #expect(result.rows == [["`x` [l](u)", "a | b"]])
    }

    @Test func shortAndLongRowsAreFittedToTheHeader() throws {
        let result = try #require(table(AgentMarkdown.blocks("| A | B |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |").first))
        #expect(result.rows == [["1", ""], ["1", "2"]])
    }

    @Test func withoutADelimiterRowItIsAParagraph() {
        #expect(AgentMarkdown.blocks("| A | B |") == [.paragraph("| A | B |")])
        #expect(AgentMarkdown.blocks("| A | B |\n| 1 | 2 |") == [.paragraph("| A | B |\n| 1 | 2 |")])
    }

    @Test func everyPrefixOfAStreamingTableGivesSensibleBlocks() throws {
        let full = "Text\n\n| A | B | C |\n|---|:-:|:--|\n| 1 | 2 | 3 |\n| 3 | 4 | 5 |\n\nKonec"
        var seen = false
        for count in 0...full.count {
            let hasTable = AgentMarkdown.blocks(String(full.prefix(count))).contains { table($0) != nil }
            if hasTable { seen = true }
            // From the first prefix that has the table on, every longer one keeps it (the text does not jump back).
            if seen { #expect(hasTable, "prefix \(count) lost the table") }
        }
        #expect(seen)
        // The delimiter row on its way, also with a lone colon at its end.
        for text in ["| A | B |\n|---|:", "| A | B | C |\n|---|:-:|:", "| A | B | C |\n|---|:-"] {
            #expect(table(AgentMarkdown.blocks(text).first) != nil, "\(text)")
        }
        // The delimiter row being written (fewer cells) is already a table with an empty body.
        let partial = try #require(table(AgentMarkdown.blocks("| A | B |\n|---|").first))
        #expect(partial.header == ["A", "B"])
        #expect(partial.rows.isEmpty)
        // A half-written row is padded.
        let row = try #require(table(AgentMarkdown.blocks("| A | B |\n|---|---|\n| 1 |").first))
        #expect(row.rows == [["1", ""]])
    }

    @Test func aTableAfterAParagraphLineEndsTheParagraph() {
        let blocks = AgentMarkdown.blocks("Přehled:\n| A |\n|---|\n| 1 |\nDál")
        #expect(blocks.count == 3)
        #expect(blocks[0] == .paragraph("Přehled:"))
        #expect(table(blocks[1])?.rows == [["1"]])
        #expect(blocks[2] == .paragraph("Dál"))
    }

    @Test func aTableUnderAnItemBelongsToTheItem() {
        let blocks = AgentMarkdown.blocks("- Položka\n  | A |\n  |---|\n  | 1 |\n- Další")
        guard case .list(let list) = blocks.first else {
            Issue.record("expected a list")
            return
        }
        #expect(blocks.count == 1)
        #expect(list.items.count == 2)
        #expect(table(list.items[0].children.first)?.rows == [["1"]])
    }

    @Test func anItemOrAHeadingIsNeitherAHeaderNorARowOfATable() {
        #expect(AgentMarkdown.blocks("- a | b\n|---|---|").allSatisfy { table($0) == nil })
        #expect(AgentMarkdown.blocks("# Title | x\n|---|---|").allSatisfy { table($0) == nil })
        let blocks = AgentMarkdown.blocks("| A |\n|---|\n| 1 |\n- a | b\n# H | x")
        #expect(table(blocks.first)?.rows == [["1"]])
    }

    @Test func aHeadingIndentedUnderANestedItemEndsTheTableThere() {
        let text = "- Parent\n  - Child\n    | A |\n    |---|\n    | 1 |\n    # Heading | suffix"
        guard case .list(let outer) = AgentMarkdown.blocks(text).first,
            case .list(let inner)? = outer.items.first?.children.first
        else {
            Issue.record("expected nested lists")
            return
        }
        let children = inner.items[0].children
        #expect(table(children.first)?.rows == [["1"]])
        #expect(children.contains(.heading(level: 1, text: "Heading | suffix")))
    }

    @Test func aTableOfAnItemDoesNotTakeTheLinesThatLeaveTheItem() {
        let blocks = AgentMarkdown.blocks("- Item\n  | A |\n  |---|\n  | 1 |\nOutside | suffix")
        guard case .list(let list) = blocks.first else {
            Issue.record("expected a list")
            return
        }
        #expect(table(list.items[0].children.first)?.rows == [["1"]])
        #expect(blocks.count == 2)
        #expect(blocks[1] == .paragraph("Outside | suffix"))
        // Also a nested one: a line of the outer item ends the table of the inner one.
        let nested = AgentMarkdown.blocks("- A\n  - B\n    | X |\n    |---|\n    | 1 |\n  | two | rows |")
        guard case .list(let outer) = nested.first, case .list(let inner)? = outer.items.first?.children.first else {
            Issue.record("expected nested lists")
            return
        }
        #expect(table(inner.items[0].children.first)?.rows == [["1"]])
    }

    @Test func aPairOfBackslashesDoesNotEscapeThePipeAfterIt() throws {
        // `\\|` is a backslash and a cell border, `\|` is a pipe in the text.
        let body = try #require(table(AgentMarkdown.blocks("| A | B |\n|---|---|\n| path\\\\| value |").first))
        #expect(body.rows == [["path\\\\", "value"]])
        let header = try #require(table(AgentMarkdown.blocks("| path\\\\| value |\n|---|---|\n| 1 | 2 |").first))
        #expect(header.header == ["path\\\\", "value"])
        #expect(header.rows == [["1", "2"]])
        let escaped = try #require(table(AgentMarkdown.blocks("| A | B |\n|---|---|\n| a \\| b | c |").first))
        #expect(escaped.rows == [["a | b", "c"]])
        // Three backslashes: a pair, then an escaped pipe.
        let three = try #require(table(AgentMarkdown.blocks("| A | B |\n|---|---|\n| x\\\\\\| y | z |").first))
        #expect(three.rows == [["x\\\\| y", "z"]])
    }

    @Test func aTableInACodeFenceStaysCode() {
        let blocks = AgentMarkdown.blocks("```\n| A |\n|---|\n```")
        #expect(blocks == [.code(language: nil, text: "| A |\n|---|", isClosed: true)])
    }
}
