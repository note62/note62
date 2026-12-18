import Testing

@testable import EditorKit

@Suite struct EnterTests {
    @Test(arguments: [
        ("- a|", "- a\n- |"),
        ("* a|", "* a\n* |"),
        ("+ a|", "+ a\n+ |"),
        ("1. a|", "1. a\n2. |"),
        ("9. a|", "9. a\n10. |"),
        ("1) a|", "1) a\n2) |"),
        ("9) [ ] a|", "9) [ ] a\n10) [ ] |"),
        ("- [ ] a|", "- [ ] a\n- [ ] |"),
        ("- [x] a|", "- [x] a\n- [ ] |"),
        ("- [@] a|", "- [@] a\n- [ ] |"),
        ("- [-] a|", "- [-] a\n- [ ] |"),
        ("1. [ ] a|", "1. [ ] a\n2. [ ] |"),
        ("    - a|", "    - a\n    - |"),
        ("> - a|", "> - a\n> - |"),
        ("> - [ ] a|", "> - [ ] a\n> - [ ] |"),
        ("- ab|cd", "- ab\n- |cd"),
        ("- a|\n- b", "- a\n- |\n- b"),
        ("Text\n- a|", "Text\n- a\n- |"),
    ])
    func continuesList(input: String, expected: String) {
        #expect(run(.newline, input) == expected)
    }

    @Test(arguments: [
        ("- |", "|"),
        ("- [ ] |", "|"),
        ("1. |", "|"),
        ("1) |", "|"),
        ("    - |", "|"),
        ("> - |", "> |"),
        ("a\n- |", "a\n|"),
        ("- a\n- |\n- b", "- a\n|\n- b"),
    ])
    func emptyItemEndsList(input: String, expected: String) {
        #expect(run(.newline, input) == expected)
    }

    @Test(arguments: [
        "plain text|",
        "|",
        "-| a",
        "|- a",
        "‹- a›",
        "1234567890. a|",
        "-a|",
        "1)a|",
        "(1) a|",
        "1234567890) a|",
    ])
    func leavesTheKeyAlone(input: String) {
        #expect(run(.newline, input) == nil)
    }

    @Test func codeAndFrontmatterAreLeftAlone() {
        #expect(run(.newline, "- a|", kind: .code) == nil)
        #expect(run(.newline, "- a|", kind: .frontmatter) == nil)
    }

    @Test func handlesEmoji() {
        #expect(run(.newline, "- 🚲 kolo|") == "- 🚲 kolo\n- |")
    }
}

@Suite struct IndentTests {
    @Test(arguments: [
        ("- a|", "    - a|"),
        ("-| a", "    -| a"),
        ("- [ ] a|", "    - [ ] a|"),
        ("    - a|", "        - a|"),
        ("> - a|", ">     - a|"),
        ("- a\n- b|", "- a\n    - b|"),
        ("‹- a\n- b›", "    ‹- a\n    - b›"),
    ])
    func indents(input: String, expected: String) {
        #expect(run(.indent, input) == expected)
    }

    @Test(arguments: [
        ("    - a|", "- a|"),
        ("        - a|", "    - a|"),
        ("  - a|", "- a|"),
        ("\t- a|", "- a|"),
        ("‹    - a\n    - b›", "‹- a\n- b›"),
        ("> -     a|", nil),
    ])
    func outdents(input: String, expected: String?) {
        #expect(run(.outdent, input) == expected)
    }

    @Test func outdentAtTheLeftEdgeChangesNothing() {
        #expect(run(.outdent, "- a|") == nil)
    }

    @Test func plainTextHasNoIndentCommand() {
        #expect(run(.indent, "text|") == nil)
        #expect(run(.indent, "- a|", kind: .code) == nil)
    }
}

@Suite struct TableTests {
    @Test func tabMovesToTheNextCell() {
        #expect(run(.indent, "| ‹a› | b |", kind: .table) == "| a | ‹b› |")
        #expect(run(.indent, "|‹a›| b |", kind: .table) == "|a| ‹b› |")
    }

    @Test func tabAtTheEndOfARowGoesToTheNextRowAndSkipsTheDelimiter() {
        #expect(
            run(.indent, "| a | ‹b› |\n| --- | --- |\n| c | d |", kind: .table)
                == "| a | b |\n| --- | --- |\n| ‹c› | d |")
    }

    @Test func tabInTheLastCellOfTheTableOnlyConsumesTheKey() {
        #expect(run(.indent, "| c | ‹d› |", kind: .table) == "| c | ‹d› |")
    }

    @Test func shiftTabMovesBack() {
        #expect(run(.outdent, "| a | ‹b› |", kind: .table) == "| ‹a› | b |")
        #expect(
            run(.outdent, "| a | b |\n| --- | --- |\n| ‹c› | d |", kind: .table)
                == "| a | ‹b› |\n| --- | --- |\n| c | d |")
    }

    @Test func emptyCellGetsACaret() {
        #expect(run(.indent, "| ‹a› |  | c |", kind: .table) == "| a | ‸ | c |")
    }

    @Test func escapedPipeIsNotACellBoundary() {
        #expect(run(.indent, "| ‹a \\| b› | c |", kind: .table) == "| a \\| b | ‹c› |")
    }

    @Test func tabInATableInAQuoteSkipsThePrefix() {
        #expect(
            run(.indent, "> | a | ‹b› |\n> | --- | --- |\n> | c | d |", kind: .table)
                == "> | a | b |\n> | --- | --- |\n> | ‹c› | d |")
        #expect(
            run(.outdent, "> | ‹a› | b |\n> | --- | --- |\n> | c | d |", kind: .table)
                == "> | ‹a› | b |\n> | --- | --- |\n> | c | d |")
        #expect(
            run(.outdent, "> | a | b |\n> | --- | --- |\n> | ‹c› | d |", kind: .table)
                == "> | a | ‹b› |\n> | --- | --- |\n> | c | d |")
        #expect(run(.indent, "> | ‹a› | b |", kind: .table) == "> | a | ‹b› |")
    }

    @Test func tabStopsAtTheEndOfTheQuoteOfTheTable() {
        // The line after the quote is prose, not a row of the table.
        // Tab in the last cell adds a row of the quote (TableRowCommandTests); the prose is not part of the table.
        #expect(
            run(.indent, "> | a | b |\n> | --- | --- |\n> | c | ‹d› |\noutside | prose", kind: .table)
                == "> | a | b |\n> | --- | --- |\n> | c | d |\n> | ‸| |\noutside | prose")
        #expect(
            run(.outdent, "before | prose\n> | ‹a› | b |\n> | --- | --- |\n> | c | d |", kind: .table)
                == "before | prose\n> | ‹a› | b |\n> | --- | --- |\n> | c | d |")
    }

    @Test func tabInATableInAListItemOrIndented() {
        #expect(run(.indent, "  | ‹a› | b |", kind: .table) == "  | a | ‹b› |")
        #expect(run(.indent, "> > | ‹a› | b |", kind: .table) == "> > | a | ‹b› |")
    }

    @Test func cellsOfARow() {
        #expect(TableNavigation.cells(of: Array("| a | b |".utf16)) == [1..<4, 5..<8])
        #expect(TableNavigation.cells(of: Array("a | b".utf16)) == [0..<2, 3..<5])
        #expect(TableNavigation.cells(of: Array("no table".utf16)).isEmpty)
    }
}

@Suite struct MoveLineTests {
    @Test(arguments: [
        ("a|\nb\nc", "b\na|\nc"),
        ("a\nb|\nc", "a\nc\nb|"),
        ("‹a\nb›\nc", "c\n‹a\nb›"),
        ("a\nb\nc|", nil),
    ])
    func movesDown(input: String, expected: String?) {
        #expect(run(.moveDown, input) == expected)
    }

    @Test(arguments: [
        ("a\nb|\nc", "b|\na\nc"),
        ("a\nb\nc|", "a\nc|\nb"),
        ("a|\nb", nil),
        ("a\n‹b\nc›", "‹b\nc›\na"),
    ])
    func movesUp(input: String, expected: String?) {
        #expect(run(.moveUp, input) == expected)
    }

    @Test func lastLineWithoutTerminatorKeepsTheTextWellFormed() {
        #expect(run(.moveUp, "a\nb|") == "b|\na")
        #expect(run(.moveDown, "a|\nb") == "b\na|")
    }

    @Test func crlfIsKept() {
        #expect(run(.moveDown, "a|\r\nb\r\nc") == "b\r\na|\r\nc")
    }

    @Test func listItemMovesWithAQuoteInsideIt() {
        #expect(
            run(.moveUp, "- previous\n- parent|\n  > child\n- next")
                == "- parent|\n  > child\n- previous\n- next")
        #expect(
            run(.moveDown, "- parent|\n  > child\n- next") == "- next\n- parent|\n  > child")
        // A quote at the level of the list is not part of the item.
        #expect(run(.moveDown, "- a|\n> q\n- b") == nil)
    }

    @Test func listItemMovesWithItsSubItems() {
        #expect(run(.moveDown, "- a|\n    - a1\n- b\n- c") == "- b\n- a|\n    - a1\n- c")
        #expect(run(.moveUp, "- a\n    - a1\n- b|\n- c") == "- b|\n- a\n    - a1\n- c")
    }

    @Test func subItemStaysUnderItsParent() {
        #expect(run(.moveDown, "- a\n    - a1|\n    - a2\n- b") == "- a\n    - a2\n    - a1|\n- b")
        // a1 is the last child of a: it does not jump out of the parent.
        #expect(run(.moveDown, "- a\n    - a1|\n- b") == nil)
        #expect(run(.moveUp, "- a\n    - a1|\n- b") == nil)
    }

    @Test func movingASubItemUpPassesTheChildrenOfItsSibling() {
        #expect(
            run(.moveUp, "- a\n    - x\n        - x1\n    - y|\n- b")
                == "- a\n    - y|\n    - x\n        - x1\n- b")
    }

    @Test func nestedItemsInAQuoteMoveWithTheirSubItems() {
        #expect(
            run(.moveDown, "> - parent|\n>     - child\n> - sibling")
                == "> - sibling\n> - parent|\n>     - child")
        #expect(
            run(.moveUp, "> - parent\n>     - child\n> - sibling|")
                == "> - sibling|\n> - parent\n>     - child")
        #expect(run(.moveUp, "> - parent\n>     - child|\n> - sibling") == nil)
    }

    @Test func aListInAQuoteDoesNotSwapWithTheLineOutsideIt() {
        #expect(run(.moveDown, "> - a|\n- b") == nil)
    }

    @Test func theSelectionStaysInsideWhenTheTerminatorMovesAway() {
        // The line that is moved below the last (unterminated) line loses its line break.
        #expect(run(.moveDown, "‹a\n›b") == "b\n‹a›")
        #expect(run(.moveUp, "a\n‹b›") == "‹b›\na")
    }

    @Test func aLooseItemMovesWithChildrenSeparatedByABlankLine() {
        #expect(
            run(.moveUp, "- preceding\n- parent|\n\n    - child\n- next")
                == "- parent|\n\n    - child\n- preceding\n- next")
        #expect(
            run(.moveDown, "- parent|\n\n    - child\n- next")
                == "- next\n- parent|\n\n    - child")
        // The sibling below brings its own loose children.
        #expect(
            run(.moveUp, "- a\n\n    - a1\n- b|\n- c")
                == "- b|\n- a\n\n    - a1\n- c")
    }

    @Test func aBlankLineAloneDoesNotMakeTheNextItemAChild() {
        #expect(run(.moveDown, "- a|\n\n- b\n- c") == nil)
    }

    @Test func lastEmptyLineIsNotMoved() {
        #expect(run(.moveUp, "a\n|") == nil)
        #expect(run(.moveDown, "a|\n") == nil)
    }
}
