import Foundation
import Testing

@testable import EditorKit

// `‸` is the caret in these texts (`|` is a pipe of a table), `‹…›` a selection.

private func row(_ action: TableRowAction, _ marked: String, kind: LineKind = .table) -> String? {
    run(.tableRow(action), marked, kind: kind)
}

private let head = "| a | b |\n| - | - |\n"

@Suite struct InsertTableRowTests {
    @Test func belowADataRow() {
        #expect(row(.insertBelow, head + "| c‸ | d |\n| e | f |") == head + "| c | d |\n| ‸| |\n| e | f |")
        #expect(row(.insertBelow, head + "| c | d |‸") == head + "| c | d |\n| ‸| |")
        #expect(row(.insertBelow, head + "| c | d |‸\n") == head + "| c | d |\n| ‸| |\n")
    }

    @Test func aboveADataRow() {
        #expect(row(.insertAbove, head + "| c‸ | d |") == head + "| ‸| |\n| c | d |")
        #expect(row(.insertAbove, head + "| c | d |\n| e | ‸f |") == head + "| c | d |\n| ‸| |\n| e | f |")
    }

    @Test func belowTheHeaderGoesBelowTheDelimiterRow() {
        #expect(row(.insertBelow, "| a‸ | b |\n| - | - |\n| c | d |") == head + "| ‸| |\n| c | d |")
        #expect(row(.insertBelow, "| a | b |\n| - | -‸ |") == head + "| ‸| |")
    }

    @Test func aboveTheHeaderOrTheDelimiterRowIsUnavailable() {
        #expect(row(.insertAbove, "| a‸ | b |\n| - | - |\n| c | d |") == nil)
        #expect(row(.insertAbove, "| a | b |\n| -‸ | - |\n| c | d |") == nil)
    }

    @Test func outsideATableNothingHappens() {
        #expect(row(.insertBelow, "text‸") == nil)
        #expect(row(.insertBelow, "| a‸ | b |") == nil)
        #expect(row(.insertBelow, head + "| c‸ | d |", kind: .frontmatter) == nil)
        #expect(row(.insertBelow, head + "| c‸ | d |", kind: .code) == nil)
    }

    @Test func aSelectionOverMoreLinesIsNoRow() {
        #expect(row(.insertBelow, head + "| ‹c | d |\n| e› | f |") == nil)
        #expect(row(.insertBelow, head + "| ‹c› | d |") == head + "| c | d |\n| ‸| |")
    }

    @Test func theNewRowHasAsManyCellsAsTheDelimiterRow() {
        #expect(
            row(.insertBelow, "| a | b | c |\n| - | - | - |\n| d‸ | e | f |")
                == "| a | b | c |\n| - | - | - |\n| d | e | f |\n| ‸| | |")
        #expect(row(.insertBelow, "a | b\n- | -\nc‸ | d") == "a | b\n- | -\nc | d\n| ‸| |")
    }

    @Test func mergedCellsAndEscapedPipesStayWhole() {
        #expect(
            row(.insertBelow, "| a || b |\n| - | - | - |\n| c‸ || d |")
                == "| a || b |\n| - | - | - |\n| c || d |\n| ‸| | |")
        #expect(
            row(.insertBelow, "| a \\| x | b |\n| - | - |\n| c \\|‸ d | e |")
                == "| a \\| x | b |\n| - | - |\n| c \\| d | e |\n| ‸| |")
        #expect(
            row(.insertBelow, "| `a|b` | c |\n| - | - |\n| d‸ | e |") == "| `a|b` | c |\n| - | - |\n| d | e |\n| ‸| |")
    }

    @Test func crlfIsKept() {
        #expect(
            row(.insertBelow, "| a | b |\r\n| - | - |\r\n| c‸ | d |\r\n| e | f |")
                == "| a | b |\r\n| - | - |\r\n| c | d |\r\n| ‸| |\r\n| e | f |")
        #expect(
            row(.insertAbove, "| a | b |\r\n| - | - |\r\n| c‸ | d |")
                == "| a | b |\r\n| - | - |\r\n| ‸| |\r\n| c | d |")
        // The last line has no line break of its own: the one of the first line is used.
        #expect(
            row(.insertBelow, "| a | b |\r\n| - | - |\r\n| c | d‸ |")
                == "| a | b |\r\n| - | - |\r\n| c | d |\r\n| ‸| |")
    }

    @Test func aQuoteKeepsItsPrefix() {
        #expect(
            row(.insertBelow, "> | a | b |\n> | - | - |\n> | c‸ | d |\n> | e | f |")
                == "> | a | b |\n> | - | - |\n> | c | d |\n> | ‸| |\n> | e | f |")
        #expect(
            row(.insertAbove, "> > | a | b |\n> > | - | - |\n> > | c‸ | d |")
                == "> > | a | b |\n> > | - | - |\n> > | ‸| |\n> > | c | d |")
    }

    @Test func aListItemKeepsItsIndentation() {
        #expect(
            row(.insertBelow, "- | a | b |\n  | - | - |\n  | c‸ | d |")
                == "- | a | b |\n  | - | - |\n  | c | d |\n  | ‸| |")
        // From the header the row goes below the delimiter row, which has the indentation already.
        #expect(
            row(.insertBelow, "- | a‸ | b |\n  | - | - |\n  | c | d |")
                == "- | a | b |\n  | - | - |\n  | ‸| |\n  | c | d |")
    }

    @Test func aLineOutsideTheQuoteIsNoRowOfTheTable() {
        #expect(
            row(.insertBelow, "> | a | b |\n> | - | - |\n> | c | d‸ |\nprose | text")
                == "> | a | b |\n> | - | - |\n> | c | d |\n> | ‸| |\nprose | text")
    }

    @Test func aMultilineRowIsLeftAlone() {
        #expect(row(.insertBelow, head + "| c‸ | d \\\n| e | f |") == nil)
    }
}

@Suite struct DeleteTableRowTests {
    @Test func deletesTheRowAndKeepsTheColumnOnTheNextOne() {
        #expect(row(.delete, head + "| c | d‸ |\n| e | f |") == head + "| e | ‸f |")
        #expect(row(.delete, head + "| c‸ | d |\n| e | f |\n| g | h |") == head + "| ‸e | f |\n| g | h |")
    }

    @Test func theLastRowKeepsTheCaretOnTheRowAbove() {
        #expect(row(.delete, head + "| c | d |\n| e | f‸ |") == head + "| c | ‸d |")
        #expect(row(.delete, head + "| c | d |\n| e‸ | f |\n") == head + "| ‸c | d |\n")
        #expect(row(.delete, head + "| c | d |\n| e‸ | f |\n\nafter") == head + "| ‸c | d |\n\nafter")
    }

    @Test func theOnlyRowLeavesTheCaretInTheHeader() {
        #expect(row(.delete, head + "| c | d‸ |") == "| a | ‸b |\n| - | - |")
        #expect(row(.delete, head + "| c‸ | d |\n") == "| ‸a | b |\n| - | - |\n")
    }

    @Test func headerAndDelimiterRowCannotBeDeleted() {
        #expect(row(.delete, "| a‸ | b |\n| - | - |\n| c | d |") == nil)
        #expect(row(.delete, "| a | b |\n| -‸ | - |\n| c | d |") == nil)
    }

    @Test func outsideATableNothingHappens() {
        #expect(row(.delete, "text‸") == nil)
        #expect(row(.delete, head + "| c‸ | d |", kind: .frontmatter) == nil)
    }

    @Test func crlfAndQuotes() {
        #expect(
            row(.delete, "| a | b |\r\n| - | - |\r\n| c‸ | d |\r\n| e | f |") == "| a | b |\r\n| - | - |\r\n| ‸e | f |")
        #expect(
            row(.delete, "| a | b |\r\n| - | - |\r\n| c | d |\r\n| e | f‸ |")
                == "| a | b |\r\n| - | - |\r\n| c | ‸d |")
        #expect(
            row(.delete, "> | a | b |\n> | - | - |\n> | c‸ | d |\n> | e | f |")
                == "> | a | b |\n> | - | - |\n> | ‸e | f |")
    }

    @Test func mergedCellsAndEscapedPipesAreOneRow() {
        #expect(
            row(.delete, "| a || b |\n| - | - | - |\n| c || d‸ |\n| e | f | g |")
                == "| a || b |\n| - | - | - |\n| e | f | ‸g |")
        #expect(row(.delete, head + "| c \\| x‸ | d |\n| e | f |") == head + "| ‸e | f |")
    }
}

@Suite struct TableTypingTests {
    @Test func enterAtTheEndOfTheLastRowAddsARow() {
        #expect(run(.newline, head + "| c | d |‸", kind: .table) == head + "| c | d |\n| ‸| |")
        #expect(run(.newline, head + "| c | d |  ‸", kind: .table) == head + "| c | d |  \n| ‸| |")
        #expect(run(.newline, "| a | b |\n| - | - |‸", kind: .table) == "| a | b |\n| - | - |\n| ‸| |")
        #expect(
            run(.newline, "> | a | b |\n> | - | - |\n> | c | d |‸", kind: .table)
                == "> | a | b |\n> | - | - |\n> | c | d |\n> | ‸| |")
    }

    @Test func enterOnAnEmptyLastRowEndsTheTable() {
        #expect(run(.newline, head + "| c | d |\n| | |‸", kind: .table) == head + "| c | d |\n\n‸")
        // The blank line is there already: the caret goes to it.
        #expect(run(.newline, head + "| c | d |\n| | |‸\n", kind: .table) == head + "| c | d |\n\n‸")
        // A line of text under the table is a row of it to the tokenizer (and the preview): not the last one.
        #expect(run(.newline, head + "| c | d |\n|  |  |‸\ntext", kind: .table) == nil)
        #expect(
            run(.newline, "> | a | b |\n> | - | - |\n> | | |‸", kind: .table) == "> | a | b |\n> | - | - |\n> \n> ‸")
        // The row of the only one: the table stays with its header.
        #expect(run(.newline, head + "| | |‸", kind: .table) == head + "\n‸")
    }

    @Test func enterElsewhereInTheTableIsLeftAlone() {
        #expect(run(.newline, head + "| c | d‸ |", kind: .table) == nil)
        #expect(run(.newline, head + "| c‸ | d |\n| e | f |", kind: .table) == nil)
        #expect(run(.newline, head + "| c | d |‸\n| e | f |", kind: .table) == nil)
        #expect(run(.newline, "| a | b |‸", kind: .table) == nil)
        #expect(run(.newline, head + "| c | d |‹›", kind: .table) != nil)
        #expect(run(.newline, head + "| c | ‹d |›", kind: .table) == nil)
    }

    @Test func enterInACrlfTableKeepsTheLineBreak() {
        #expect(
            run(.newline, "| a | b |\r\n| - | - |\r\n| c | d |‸\r\n", kind: .table)
                == "| a | b |\r\n| - | - |\r\n| c | d |\r\n| ‸| |\r\n")
    }

    @Test func tabInTheLastCellAddsARow() {
        #expect(run(.indent, head + "| c | ‹d› |", kind: .table) == head + "| c | d |\n| ‸| |")
        #expect(run(.indent, head + "| c | d‸ |\n", kind: .table) == head + "| c | d |\n| ‸| |\n")
        #expect(run(.indent, "| a | b |\n| - | -‸ |", kind: .table) == "| a | b |\n| - | - |\n| ‸| |")
        // Not in the last cell of the last row: the caret moves as before.
        #expect(run(.indent, head + "| c | d |\n| ‹e› | f |", kind: .table) == head + "| c | d |\n| e | ‹f› |")
    }

    @Test func tabInTheLastCellOfAQuoteAddsARowWithThePrefix() {
        #expect(
            run(.indent, "> | a | b |\n> | - | - |\n> | c | ‹d› |\noutside | prose", kind: .table)
                == "> | a | b |\n> | - | - |\n> | c | d |\n> | ‸| |\noutside | prose")
    }

    @Test func tabWithoutADelimiterRowAddsNothing() {
        #expect(run(.indent, "| c | ‹d› |", kind: .table) == "| c | ‹d› |")
    }

    @Test func anInlineCommentAtTheStartOfARowDoesNotEndTheTable() {
        let text = "a | b\n-- | --\n%%x%% c | d"
        #expect(run(.newline, text + "‸", kind: .table) == text + "\n| ‸| |")
        #expect(
            row(.insertBelow, "a | b\n-- | --\n%%x%% c‸ | d\ne | f") == "a | b\n-- | --\n%%x%% c | d\n| ‸| |\ne | f")
        // A comment that stays open on the line is a boundary.
        #expect(row(.delete, head + "| c | d |\n%% note‸ | x", kind: .plain) == nil)
    }

    @Test func enterAtTheEndOfARowFollowedByMoreRowsIsLeftAlone() {
        #expect(run(.newline, "a | b\n-- | --\n%%x%% c | d‸\ne | f", kind: .table) == nil)
    }

    @Test func aLongNoteNeedsNoReadingOfTheNote() {
        // The end of the table is told by the tokens (the line below is no row), so a note of 20 000 paragraphs
        // before the table makes no difference to what the key does.
        let filler = String(repeating: "Some text with a | pipe in it.\n\n", count: 20_000)
        let text = filler + head + "| c | d |‸"
        #expect(run(.newline, text, kind: .table) == filler + head + "| c | d |\n| ‸| |")
    }

    @Test func aTableAfterALongBlockOfCodeKeepsItsKeys() {
        let code = "```\n" + String(repeating: "code\n", count: 150) + "```\n"
        #expect(run(.newline, code + head + "| c | d |‸", kind: .table) == code + head + "| c | d |\n| ‸| |")
        let math = "$$\n" + String(repeating: "x\n", count: 150) + "$$\n"
        #expect(run(.newline, math + head + "| c | d |‸", kind: .table) == math + head + "| c | d |\n| ‸| |")
    }

    @Test func keysInCodeMathAndCommentsAreLeftAlone() {
        #expect(run(.newline, "$$\n" + head + "| c | d |‸\nprose\nmore prose\n$$", kind: .code) == nil)
        #expect(run(.newline, "```\n" + head + "| c | d |‸\n```", kind: .code) == nil)
        let comment = "%%\n" + head + "| c | d |‸\nprose\nmore prose\n%%"
        #expect(run(.newline, comment, kind: .plain) == nil)
    }

    @Test func theTokensSayWhetherTheLineIsTheLastRow() {
        let text = (head + "| c | d |\n| e | f |\n# next | section") as NSString
        let model = SyntaxModel(text as String)
        let rows = [(0, false), (10, false), (20, false), (31, true), (42, false)]
        for (location, expected) in rows { #expect(model.isLastTableLine(at: location, in: text) == expected) }
        let end = (head + "| c | d |") as NSString
        #expect(SyntaxModel(end as String).isLastTableLine(at: end.length, in: end))
    }

    @Test func enterInTheFirstCellOfAnEmptyLastRowEndsTheTable() {
        #expect(run(.newline, head + "| c | d |\n| ‸| |", kind: .table) == head + "| c | d |\n\n‸")
        #expect(run(.newline, head + "| c | d |\n| | ‸|", kind: .table) == head + "| c | d |\n\n‸")
    }

    @Test func withoutSettledTokensEnterAndTabAddNoRow() {
        let context = EditorContext(lineKind: .table, isLastTableLine: false)
        let enter = Marked(head + "| c | d |‸")
        #expect(
            EditorCommands.edit(.newline, in: enter.text as NSString, selection: enter.selection, context: context)
                == nil)
        let tab = Marked(head + "| c | ‹d› |")
        let edit = EditorCommands.edit(.indent, in: tab.text as NSString, selection: tab.selection, context: context)
        #expect(edit == nil || !edit!.replacement.contains("| |"))
    }

    @Test func shortcutsDoNotCollide() {
        let chords = EditorKeyMap.bindings.map(\.chord)
        #expect(Set(chords).count == chords.count)
        #expect(EditorKeyMap.command(for: KeyChord("return", [.command, .option])) == .tableRow(.insertBelow))
        #expect(EditorKeyMap.command(for: KeyChord("return", [.command, .option, .shift])) == .tableRow(.insertAbove))
        #expect(EditorKeyMap.command(for: KeyChord("delete", [.command, .option])) == .tableRow(.delete))
    }

    @Test func tablesInFollowingListItemsAreSeparate() {
        let second = "- | e | f |\n  | - | - |\n  | g | h |"
        #expect(row(.delete, "- | a | b |\n  | - | - |\n  | c | d |\n- | e‸ | f |\n  | - | - |\n  | g | h |") == nil)
        #expect(
            row(.insertAbove, "- | a | b |\n  | - | - |\n  | c | d |\n- | e‸ | f |\n  | - | - |\n  | g | h |") == nil)
        #expect(
            row(.delete, "- | a | b |\n  | - | - |\n  | c‸ | d |\n" + second)
                == "- | ‸a | b |\n  | - | - |\n" + second)
    }

    @Test func tabInTheLastCellAddsARowBeforeAHeadingOrAnotherTable() {
        #expect(
            run(.indent, head + "| c | ‹d› |\n# next | section", kind: .table)
                == head + "| c | d |\n| ‸| |\n# next | section")
        let second = "- | e | f |\n  | - | - |\n  | g | h |"
        #expect(
            run(.indent, "- | a | b |\n  | - | - |\n  | c | ‹d› |\n" + second, kind: .table)
                == "- | a | b |\n  | - | - |\n  | c | d |\n  | ‸| |\n" + second)
    }

    @Test func aParagraphBelowAListItemIsNoRowOfItsTable() {
        let item = "- | a | b |\n  | - | - |\n  | c | d |"
        #expect(row(.delete, item + "\noutside‸ | paragraph", kind: .plain) == nil)
        #expect(
            run(.indent, "- | a | b |\n  | - | - |\n  | c | ‹d› |\noutside | paragraph", kind: .table)
                == item + "\n  | ‸| |\noutside | paragraph")
        #expect(row(.delete, item.replacingOccurrences(of: "c |", with: "c‸ |") + "\noutside | paragraph") != nil)
    }

    @Test func aTableInARawHTMLBlockIsNoTable() {
        let html = "<pre>\n| a | b |\n| - | - |\n| c | d |‸\n</pre>"
        #expect(run(.newline, html, kind: .table) == nil)
        #expect(row(.delete, html.replacingOccurrences(of: "| d |‸", with: "‸| d |")) == nil)
        #expect(run(.indent, html.replacingOccurrences(of: "| d |‸", with: "| ‹d› |"), kind: .table) != nil)
    }

    @Test func aTabIndentedListTableIsOneTable() {
        let item = "- | a | b |\n\t| - | - |\n\t| c‸ | d |"
        #expect(row(.insertBelow, item) == "- | a | b |\n\t| - | - |\n\t| c | d |\n\t| ‸| |")
        #expect(row(.delete, item + "\noutside | paragraph") != nil)
    }

    @Test func aTableInACommentIsNoTable() {
        let comment = "%%\n| a | b |\n| - | - |\n| c | d |‸\n%%"
        #expect(run(.newline, comment, kind: .plain) == nil)
        #expect(row(.insertBelow, comment, kind: .plain) == nil)
    }

    @Test func aLineOfTextBetweenRowsIsPartOfTheTable() {
        // The tokenizer (and the preview) take `text` for a row of the table, so the table goes on over it.
        let table = "| a | b |\n| - | - |\ntext\n| c | d |"
        #expect(run(.newline, table + "‸", kind: .table) == table + "\n| ‸| |")
        #expect(
            run(.indent, table.replacingOccurrences(of: "| d |", with: "| ‹d› |"), kind: .table) == table + "\n| ‸| |")
        #expect(row(.insertBelow, "| a | b |\n| - | - |\ntext\n| c‸ | d |") == table + "\n| ‸| |")
    }

    @Test func aCaptionInAQuoteOrAnItemIsNoRow() {
        let quote = "> | a | b |\n> | - | - |\n> | c | d |‸\n> [Caption]"
        #expect(run(.newline, quote, kind: .table) == "> | a | b |\n> | - | - |\n> | c | d |\n> | ‸| |\n> [Caption]")
        let item = "- | a | b |\n  | - | - |\n  | c | d |‸\n  [Caption]"
        #expect(run(.newline, item, kind: .table) == "- | a | b |\n  | - | - |\n  | c | d |\n  | ‸| |\n  [Caption]")
    }

    @Test func aCaptionIsNoRow() {
        let table = head + "| c | d |\n[Left | Right]"
        #expect(row(.delete, head + "| c | d |\n[Left‸ | Right]") == nil)
        #expect(
            run(.newline, head + "| c | d |‸\n[Left | Right]", kind: .table) == head
                + "| c | d |\n| ‸| |\n[Left | Right]")
        #expect(row(.insertBelow, head + "| c‸ | d |\n[Left | Right]") != nil && !table.isEmpty)
    }

    @Test func aHeadingWithAPipeEndsTheTable() {
        let text = head + "| c | d |\n# next | section"
        #expect(row(.delete, head + "| c | d |\n# next‸ | section", kind: .plain) == nil)
        #expect(row(.insertBelow, head + "| c | d |\n# next‸ | section", kind: .plain) == nil)
        #expect(
            row(.insertBelow, head + "| c‸ | d |\n# next | section", kind: .plain)
                == head + "| c | d |\n| ‸| |\n# next | section")
        #expect(run(.newline, head + "| c | d |‸\n# next | section", kind: .table) != nil)
        #expect(text.contains("#"))
    }

    @Test func tablesTheTokenizerDoesNotKnowAreEditable() {
        // `a | b` over `- | -` is no table token, so the line is plain to the keys.
        #expect(row(.insertBelow, "a | b\n- | -\nc‸ | d", kind: .plain) == "a | b\n- | -\nc | d\n| ‸| |")
        // Enter and Tab need the tokens: a table they do not know gets no row from the keys.
        #expect(run(.newline, "a | b\n- | -\nc | d‸", kind: .plain) == nil)
        #expect(run(.newline, "text‸", kind: .plain) == nil)
        #expect(run(.newline, "a | b‸", kind: .plain) == nil)
        let text = "a | b\n- | -\nc | d" as NSString
        #expect(TableRows.isTableLine(in: text, at: text.length - 1))
    }

    @Test func theTokenizerTellsATableFromCode() {
        let table = "text\n\n" + head + "| c | d |" as NSString
        #expect(TableRows.isTableLine(in: table, at: table.length - 3))
        let code = "```\n" + head + "| c | d |\n```" as NSString
        #expect(!TableRows.isTableLine(in: code, at: code.length - 8))
        #expect(!TableRows.isTableLine(in: "just a | pipe" as NSString, at: 3))
    }
}
