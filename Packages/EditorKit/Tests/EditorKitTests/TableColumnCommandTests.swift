import Foundation
import Testing

@testable import EditorKit

// `‸` is the caret in these texts (`|` is a pipe of a table).

private func column(_ action: TableColumnAction, _ marked: String, kind: LineKind = .table) -> String? {
    run(.tableColumn(action), marked, kind: kind)
}

@Suite struct InsertTableColumnTests {
    @Test func leftAndRightOfTheColumnWithTheCaret() {
        #expect(
            column(.insertLeft, "| a | b‸ | c |\n| - | :-: | --: |\n| 1 | 2 | 3 |")
                == "| a | ‸| b | c |\n| - | --- | :-: | --: |\n| 1 | | 2 | 3 |")
        #expect(
            column(.insertRight, "| a | b‸ | c |\n| - | :-: | --: |\n| 1 | 2 | 3 |")
                == "| a | b | ‸| c |\n| - | :-: | --- | --: |\n| 1 | 2 | | 3 |")
    }

    @Test func atTheEdgesOfTheTable() {
        #expect(
            column(.insertLeft, "| a‸ | b |\n| - | - |\n| 1 | 2 |") == "| ‸| a | b |\n| --- | - | - |\n| | 1 | 2 |")
        #expect(
            column(.insertRight, "| a | b‸ |\n| - | - |\n| 1 | 2 |") == "| a | b | ‸|\n| - | - | --- |\n| 1 | 2 | |")
    }

    @Test func theCaretMayBeInAnyRow() {
        #expect(
            column(.insertRight, "| a | b |\n| - | - |\n| 1‸ | 2 |") == "| a | ‸| b |\n| - | --- | - |\n| 1 | | 2 |")
        #expect(column(.insertRight, "| a | b |\n| -‸ | - |") == "| a | ‸| b |\n| - | --- | - |")
    }

    @Test func aTableWithoutOuterPipes() {
        #expect(column(.insertLeft, "a‸ | b\n- | -\n1 | 2") == "| ‸| a | b\n| --- | - | -\n| | 1 | 2")
        #expect(column(.insertRight, "a | b‸\n- | -\n1 | 2") == "a | b | ‸|\n- | - | --- |\n1 | 2 | |")
        #expect(column(.insertRight, "a‸ | b\n- | -\n1 | 2") == "a | ‸| b\n- | --- | -\n1 | | 2")
    }

    @Test func aShortRowGetsNoGap() {
        // the new cell is the next one of the short row
        #expect(
            column(.insertRight, "| a | b |\n| - | - |\n| 1‸ |\n| 2 | 3 |")
                == "| a | ‸| b |\n| - | --- | - |\n| 1 | |\n| 2 | | 3 |")
        // the row ends before the new column: it stays as it is
        #expect(
            column(.insertRight, "| a | b |\n| - | - |\n| 1 |\n| 2 | 3‸ |")
                == "| a | b | ‸|\n| - | - | --- |\n| 1 |\n| 2 | 3 | |")
    }

    @Test func escapedPipesAndCodeSpansAreNoBoundaries() {
        #expect(
            column(.insertLeft, "| a \\| x | b |\n| - | - |\n| `p|q`‸ | 2 |")
                == "| ‸| a \\| x | b |\n| --- | - | - |\n| | `p|q` | 2 |")
    }

    @Test func quotesAndListItemsKeepTheirPrefix() {
        #expect(
            column(.insertRight, "> | a‸ | b |\n> | - | - |\n> | 1 | 2 |")
                == "> | a | ‸| b |\n> | - | --- | - |\n> | 1 | | 2 |")
        #expect(
            column(.insertRight, "- | a‸ | b |\n  | - | - |\n  | 1 | 2 |")
                == "- | a | ‸| b |\n  | - | --- | - |\n  | 1 | | 2 |")
    }

    @Test func windowsLineBreaksStay() {
        #expect(
            column(.insertLeft, "| a‸ | b |\r\n| - | - |\r\n| 1 | 2 |")
                == "| ‸| a | b |\r\n| --- | - | - |\r\n| | 1 | 2 |")
    }

    @Test func mergedCellsMakeItUnavailable() {
        #expect(column(.insertRight, "| a‸ | b |\n| - | - |\n| 1 || 2 |") == nil)
        #expect(column(.insertRight, "| a‸ | b |\n| - | - |\n| 1 | 2 |\n| ^^ | 3 |") == nil)
    }

    @Test func outsideATableNothingHappens() {
        #expect(column(.insertRight, "text‸") == nil)
        #expect(column(.insertRight, "| a‸ | b |") == nil)
        #expect(column(.insertRight, "| a | b |\n| - | - |\n| 1‸ | 2 |", kind: .code) == nil)
        #expect(column(.insertRight, "| a | b |\n| - | - |\n| ‹1 | 2 |\n| 3› | 4 |") == nil)
    }

    @Test func theTableIsNotAligned() {
        #expect(
            column(.insertLeft, "| name | b |\n| ---- | - |\n| x‸ | y |")
                == "| ‸| name | b |\n| --- | ---- | - |\n| | x | y |")
    }
}

@Suite struct DeleteTableColumnTests {
    @Test func theColumnWithTheCaretGoes() {
        #expect(
            column(.delete, "| a | b‸ | c |\n| - | :-: | --: |\n| 1 | 2 | 3 |") == "| a | ‸c |\n| - | --: |\n| 1 | 3 |")
        #expect(column(.delete, "| a‸ | b |\n| - | - |\n| 1 | 2 |") == "| ‸b |\n| - |\n| 2 |")
        #expect(column(.delete, "| a | b‸ |\n| - | - |\n| 1 | 2 |") == "| ‸a |\n| - |\n| 1 |")
    }

    @Test func theCaretStaysInTheSameRow() {
        #expect(column(.delete, "| a | b |\n| - | - |\n| 1 | 2‸ |") == "| a |\n| - |\n| ‸1 |")
        #expect(column(.delete, "| a | b |\n| - | - |\n| 1‸ | 2 |") == "| b |\n| - |\n| ‸2 |")
    }

    @Test func theLastColumnStays() {
        #expect(column(.delete, "| a‸ |\n| - |\n| 1 |") == nil)
    }

    @Test func aTableWithoutOuterPipesStaysATable() {
        #expect(column(.delete, "a‸ | b\n- | -\n1 | 2") == "| ‸b\n| -\n| 2")
        #expect(column(.delete, "a | b‸\n- | -\n1 | 2") == "‸a |\n- |\n1 |")
        #expect(column(.delete, "a | b‸ | c\n- | - | -\n1 | 2 | 3") == "a | ‸c\n- | -\n1 | 3")
    }

    @Test func contentThatLooksLikeABlockKeepsALeadingPipe() {
        #expect(column(.delete, "a‸ | # b | c\n--- | --- | ---") == "| ‸# b | c\n --- | ---")
    }

    @Test func aBackslashThatBecomesTheEndKeepsTheTrailingPipe() {
        #expect(column(.delete, "a | b\\ | c‸\n--- | --- | ---") == "a | ‸b\\ |\n--- | --- ")
    }

    @Test func anEmptyCellThatBecomesTheEdgeKeepsItsPipe() {
        #expect(column(.delete, "a‸ | | b\n- | - | -\n1 | | 3") == "| ‸| b\n - | -\n| | 3")
        #expect(column(.delete, "a | | b‸\n- | - | -\n1 | | 3") == "a | ‸|\n- | - \n1 | |")
    }

    @Test func escapedPipesAndShortRows() {
        #expect(
            column(.delete, "| a \\| x‸ | b |\n| - | - |\n| 1 | 2 |\n| 3 |") == "| ‸b |\n| - |\n| 2 |\n| 3 |")
        #expect(column(.delete, "| a | b |\n| - | - |\n| 1 | 2‸ |\n| 3 |") == "| a |\n| - |\n| ‸1 |\n| 3 |")
    }

    @Test func quotesAndWindowsLineBreaks() {
        #expect(column(.delete, "> | a‸ | b |\n> | - | - |\n> | 1 | 2 |") == "> | ‸b |\n> | - |\n> | 2 |")
        #expect(column(.delete, "| a‸ | b |\r\n| - | - |\r\n| 1 | 2 |") == "| ‸b |\r\n| - |\r\n| 2 |")
    }

    @Test func mergedCellsMakeItUnavailable() {
        #expect(column(.delete, "| a‸ | b |\n| - | - |\n| 1 || 2 |") == nil)
    }
}

@Suite struct MoveTableColumnTests {
    @Test func swapsWithTheNeighbourAlignmentIncluded() {
        #expect(
            column(.moveLeft, "| a | b‸ | c |\n| - | :-: | --: |\n| 1 | 2 | 3 |")
                == "| ‸b | a | c |\n| :-: | - | --: |\n| 2 | 1 | 3 |")
        #expect(
            column(.moveRight, "| a | b‸ | c |\n| - | :-: | --: |\n| 1 | 2 | 3 |")
                == "| a | c | ‸b |\n| - | --: | :-: |\n| 1 | 3 | 2 |")
    }

    @Test func unavailableAtTheEdges() {
        #expect(column(.moveLeft, "| a‸ | b |\n| - | - |") == nil)
        #expect(column(.moveRight, "| a | b‸ |\n| - | - |") == nil)
        #expect(column(.moveRight, "| a‸ |\n| - |") == nil)
    }

    @Test func theSpacesAroundACellStay() {
        #expect(column(.moveRight, "|x  |  y|\n|-|-|\n|a‸ | b|") == "|y  |  x|\n|-|-|\n|b | ‸a|")
    }

    @Test func anEmptyCellStaysACell() {
        #expect(column(.moveRight, "| a | |\n| - | - |\n| 1‸ | 2 |") == "|  | a |\n| - | - |\n| 2 | ‸1 |")
    }

    @Test func anEmptyCellAtAnEdgeKeepsItsOuterPipe() {
        #expect(column(.moveRight, "a‸ | |\n- | -\n1 | 2") == "| | ‸a |\n- | -\n2 | 1")
        #expect(column(.moveRight, "| ‸| b\n| - | -\n| 1 | 2") == "| b | ‸|\n| - | -\n| 2 | 1")
        #expect(column(.moveLeft, "| a | b‸ |\n| - | - |\n| | 2 |") == "| ‸b | a |\n| - | - |\n| 2 |  |")
    }

    @Test func contentThatLooksLikeABlockKeepsALeadingPipe() {
        #expect(column(.moveRight, "a‸ | # b\n--- | ---") == "|# b | ‸a\n--- | ---")
    }

    @Test func aBackslashDoesNotEscapeThePipeAfterIt() {
        #expect(column(.moveRight, "|x‸| y\\ |\n|-|-|") == "|y\\ | ‸x |\n|-|-|")
    }

    @Test func aBackslashAtTheEndOfARowGetsATrailingPipe() {
        #expect(column(.moveRight, "a\\‸ | b\n--- | ---") == "b | ‸a\\ |\n--- | ---")
    }

    @Test func aTableWithoutOuterPipes() {
        #expect(column(.moveRight, "a‸ | b\n- | :-:\n1 | 2") == "b | ‸a\n:-: | -\n2 | 1")
    }

    @Test func aShortRowStays() {
        #expect(
            column(.moveLeft, "| a | b |\n| - | - |\n| 1 |\n| 2 | 3‸ |")
                == "| b | a |\n| - | - |\n| 1 |\n| ‸3 | 2 |")
    }

    @Test func escapedPipesQuotesAndWindowsLineBreaks() {
        #expect(
            column(.moveRight, "| a \\| x‸ | b |\n| - | - |\n| 1 | 2 |")
                == "| b | ‸a \\| x |\n| - | - |\n| 2 | 1 |")
        #expect(column(.moveRight, "> | a‸ | b |\n> | - | - |") == "> | b | ‸a |\n> | - | - |")
        #expect(
            column(.moveRight, "| a‸ | b |\r\n| - | - |\r\n| 1 | 2 |") == "| b | ‸a |\r\n| - | - |\r\n| 2 | 1 |")
    }

    @Test func mergedCellsMakeItUnavailable() {
        #expect(column(.moveRight, "| a‸ | b |\n| - | - |\n| 1 || 2 |") == nil)
    }
}

@Suite struct TableColumnDirectiveTests {
    @Test func insertingAddsALineAtTheRightPlace() {
        #expect(
            column(
                .insertLeft, "<!-- table decimal: ,\nmoney\nnumber\n-->\n| a | b‸ | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table decimal: ,\nmoney\n-\nnumber\n-->\n| a | ‸| b | c |\n| - | --- | - | - |\n| 1 | | 2 | 3 |"
        )
        #expect(
            column(.insertRight, "<!-- table\nmoney\nnumber\n-->\n| a‸ | b | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\nmoney\n-\nnumber\n-->\n| a | ‸| b | c |\n| - | --- | - | - |\n| 1 | | 2 | 3 |")
    }

    @Test func missingLinesAtTheEndAreNotAdded() {
        #expect(
            column(.insertRight, "<!-- table\nmoney\n-->\n| a | b‸ | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\nmoney\n-->\n| a | b | ‸| c |\n| - | - | --- | - |\n| 1 | 2 | | 3 |")
        #expect(
            column(.insertRight, "<!-- table\nmoney\n-->\n| a | b | c‸ |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\nmoney\n-->\n| a | b | c | ‸|\n| - | - | - | --- |\n| 1 | 2 | 3 | |")
    }

    @Test func deletingRemovesTheLineOfTheColumn() {
        #expect(
            column(
                .delete, "<!-- table decimal: ,\nmoney\nnumber\ntext\n-->\n| a | b‸ | c |\n| - | - | - |\n| 1 | 2 | 3 |"
            )
                == "<!-- table decimal: ,\nmoney\ntext\n-->\n| a | ‸c |\n| - | - |\n| 1 | 3 |")
        // the column has no line: only the cells go
        #expect(
            column(.delete, "<!-- table\nmoney\n-->\n| a | b | c‸ |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\nmoney\n-->\n| a | ‸b |\n| - | - |\n| 1 | 2 |")
    }

    @Test func movingSwapsTheLines() {
        #expect(
            column(.moveRight, "<!-- table\nmoney\nnumber\ntext\n-->\n| a‸ | b | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\nnumber\nmoney\ntext\n-->\n| b | ‸a | c |\n| - | - | - |\n| 2 | 1 | 3 |")
        #expect(
            column(.moveLeft, "<!-- table\nmoney\nnumber\ntext\n-->\n| a | b | c‸ |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\nmoney\ntext\nnumber\n-->\n| a | ‸c | b |\n| - | - | - |\n| 1 | 3 | 2 |")
    }

    @Test func movingASingleLineAcrossTheEnd() {
        // only the first column has a line: it moves with its column
        #expect(
            column(.moveRight, "<!-- table\nmoney\n-->\n| a‸ | b | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\n-\nmoney\n-->\n| b | ‸a | c |\n| - | - | - |\n| 2 | 1 | 3 |")
        // the column without a line moves before the one with it
        #expect(
            column(.moveLeft, "<!-- table\nmoney\n-->\n| a | b‸ | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\n-\nmoney\n-->\n| ‸b | a | c |\n| - | - | - |\n| 2 | 1 | 3 |")
        // the line is the last one: the column moves past the end of the comment
        #expect(
            column(.moveRight, "<!-- table\nmoney\n-->\n| a | b‸ | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\nmoney\n-->\n| a | c | ‸b |\n| - | - | - |\n| 1 | 3 | 2 |")
        #expect(
            column(.moveRight, "<!-- table\n-\nmoney\n-->\n| a | b‸ | c |\n| - | - | - |\n| 1 | 2 | 3 |")
                == "<!-- table\n-\n-\nmoney\n-->\n| a | c | ‸b |\n| - | - | - |\n| 1 | 3 | 2 |")
    }

    @Test func aCaptionAndQuotesAndListItemsAreKept() {
        #expect(
            column(.insertLeft, "<!-- table\nmoney\n-->\n[Caption]\n| a‸ | b |\n| - | - |\n| 1 | 2 |")
                == "<!-- table\n-\nmoney\n-->\n[Caption]\n| ‸| a | b |\n| --- | - | - |\n| | 1 | 2 |")
        #expect(
            column(.insertLeft, "> <!-- table\n> money\n> -->\n> | a‸ | b |\n> | - | - |")
                == "> <!-- table\n> -\n> money\n> -->\n> | ‸| a | b |\n> | --- | - | - |")
        #expect(
            column(.delete, "- <!-- table\n  money\n  number\n  -->\n  | a‸ | b |\n  | - | - |")
                == "- <!-- table\n  number\n  -->\n  | ‸b |\n  | - |")
    }

    @Test func windowsLineBreaksInTheComment() {
        #expect(
            column(.insertLeft, "<!-- table\r\nmoney\r\n-->\r\n| a‸ | b |\r\n| - | - |")
                == "<!-- table\r\n-\r\nmoney\r\n-->\r\n| ‸| a | b |\r\n| --- | - | - |")
    }

    @Test func aCommentThatIsNotAboveTheTableIsLeftAlone() {
        #expect(
            column(.insertLeft, "<!-- table\nmoney\n-->\n\n| a‸ | b |\n| - | - |")
                == "<!-- table\nmoney\n-->\n\n| ‸| a | b |\n| --- | - | - |")
        #expect(
            column(.insertLeft, "<!-- other\nmoney\n-->\n| a‸ | b |\n| - | - |")
                == "<!-- other\nmoney\n-->\n| ‸| a | b |\n| --- | - | - |")
    }

    @Test func aCsvEmbedIsNotATable() {
        #expect(column(.insertLeft, "<!-- table\nmoney\n-->\n![[data.csv‸]]") == nil)
    }
}

@Suite struct TableColumnAvailabilityTests {
    private func available(_ marked: String) -> [TableColumnAction] {
        let input = Marked(marked)
        return TableColumns.available(in: input.text as NSString, selection: input.selection)
    }

    @Test func inTheMiddleEverythingWorks() {
        #expect(available("| a | b‸ | c |\n| - | - | - |") == TableColumnAction.allCases)
    }

    @Test func atTheEdgesMovingIsLimited() {
        #expect(available("| a‸ | b |\n| - | - |") == [.insertLeft, .insertRight, .delete, .moveRight])
        #expect(available("| a | b‸ |\n| - | - |") == [.insertLeft, .insertRight, .delete, .moveLeft])
    }

    @Test func theOnlyColumnCannotGo() {
        #expect(available("| a‸ |\n| - |") == [.insertLeft, .insertRight])
    }

    @Test func nothingOutsideATableOrWithMergedCells() {
        #expect(available("text‸").isEmpty)
        #expect(available("| a‸ | b |\n| - | - |\n| 1 || 2 |").isEmpty)
    }

    @Test func theShortcutsDoNotCollide() {
        let chords = EditorKeyMap.bindings.map(\.chord)
        #expect(Set(chords).count == chords.count)
        #expect(EditorKeyMap.command(for: KeyChord("left", [.command, .option, .shift])) == .tableColumn(.insertLeft))
        #expect(
            EditorKeyMap.command(for: KeyChord("right", [.command, .option, .control])) == .tableColumn(.moveRight))
        #expect(EditorKeyMap.command(for: KeyChord("delete", [.command, .option])) == .tableRow(.delete))
    }
}
