import Foundation
import Testing

@testable import EditorKit

/// Aligns the table in marked text (`‸` is the caret, `‹…›` a selection) and returns the result marked the same
/// way, or `nil` when there is nothing to do.
private func align(_ marked: String) -> String? {
    let input = Marked(marked)
    guard let edit = TableAlign.edit(in: input.text as NSString, selection: input.selection) else { return nil }
    return Marked(text: edit.applying(to: input.text), selection: edit.selection).rendered(caret: "‸")
}

/// The lengths of the cells of the delimiter row (the second line), spaces left out.
private func dashLengths(_ text: String) -> [Int] {
    let line = text.split(separator: "\n", omittingEmptySubsequences: false)[1]
    return line.split(separator: "|").map { $0.filter { $0 != " " }.count }
}

@Suite struct TableAlignTests {
    @Test func padsTheCellsToTheWidestOne() {
        #expect(
            align("| a‸ | bb |\n| --- | --- |\n| ccc | d |")
                == "| a‸   | bb  |\n| --- | --- |\n| ccc | d   |")
    }

    @Test func alreadyAlignedIsNothing() {
        #expect(align("| a | b |\n| - | - |\n| c | d |‸") == nil)
    }

    @Test func keepsTheRatioOfTheDashes() throws {
        let input = "| a | b |\n|--|----|\n| long text | x |‸"
        let result = try #require(align(input))
        #expect(result == "| a         | b    |\n| --        | ---- |\n| long text | x    |‸")
        #expect(dashLengths(result.replacingOccurrences(of: "‸", with: "")) == [2, 4])
    }

    @Test func equalDashesStayEqual() throws {
        let result = try #require(align("| a | b |\n| --- | --- |\n| long text | x |‸"))
        let text = result.replacingOccurrences(of: "‸", with: "")
        #expect(dashLengths(text) == [3, 3])
    }

    @Test func keepsTheAlignmentColonsAndAlignsTheText() {
        #expect(
            align("| a‸ | b | c |\n|:---:|--:|:--|\n| xxxxx | yyyy | zz |")
                == "|   a‸   |    b | c   |\n| :---: |  --: | :-- |\n| xxxxx | yyyy | zz  |")
    }

    @Test func anEscapedPipeIsNoBoundary() {
        #expect(align("| a \\| b | c |\n| --- | --- |‸") == "| a \\| b | c   |\n| ---    | --- |‸")
        #expect(align("| `a\\|b` | x |\n| - | - |‸") == "| `a\\|b` | x |\n| -      | - |‸")
    }

    @Test func rowsWithMissingOrExtraCellsKeepThem() {
        #expect(
            align("| aa | b | c |\n| - | - | - |\n| 1 |\n| 1 | 22 | 3 | 4444 |‸")
                == "| aa | b  | c |\n| -  | -  | - |\n| 1  |\n| 1  | 22 | 3 | 4444 |‸")
    }

    @Test func aColspanStaysWithoutSpacesAndCoversItsColumns() {
        let input = "| Fáze | Obsah ||\n| ---- | ---- | ----- |\n| 1    | MVP  | Mac   |\n| ^^   | Sync | CloudKit |‸"
        let gap = String(repeating: " ", count: 10)
        let expected =
            "| Fáze | Obsah\(gap)||\n| ---- | ---- | -----    |\n| 1    | MVP  | Mac      |\n"
            + "| ^^   | Sync | CloudKit |‸"
        #expect(align(input) == expected)
    }

    @Test func aWideColspanCellWidensTheLastColumn() {
        let gap = String(repeating: " ", count: 12)
        #expect(
            align("| a | long header here ||\n| - | - | - |\n| 1 | 2 | 3 |‸")
                == "| a | long header here ||\n| - | - | -\(gap) |\n| 1 | 2 | 3\(gap) |‸")
    }

    @Test func rowsWithoutOuterPipesGetThem() {
        #expect(align("a | bb‸\n--|--\nccc | d") == "| a   | bb‸ |\n| --  | -- |\n| ccc | d  |")
    }

    @Test func keepsTheIndentOfTheTable() {
        #expect(
            align("  | a | b |\n  | - | - |\n  | ccc | d |‸")
                == "  | a   | b |\n  | -   | - |\n  | ccc | d |‸")
    }

    @Test func keepsTheLineBreaks() {
        #expect(align("| a | bb |\r\n| - | - |\r\n| cc | d |‸") == "| a  | bb |\r\n| -  | -  |\r\n| cc | d  |‸")
    }

    // MARK: Width

    @Test(arguments: [
        ("abc", 3), ("Příliš", 6), ("e\u{301}", 1), ("日本", 4), ("😀", 2), ("👨‍👩‍👧", 2), ("🇨🇿", 2), ("1️⃣", 2),
        ("a\u{200B}b", 2), ("", 0), ("한글", 4),
    ])
    func displayWidth(string: String, width: Int) {
        #expect(TableAlign.displayWidth(string) == width)
    }

    @Test func wideAndAccentedCharactersAlign() {
        #expect(align("| 日本 | a |\n| --- | --- |\n| x | b |‸") == "| 日本 | a   |\n| ---  | --- |\n| x    | b   |‸")
        #expect(align("| 😀 | a |\n| - | - |\n| xxx | b |‸") == "| 😀  | a |\n| -   | - |\n| xxx | b |‸")
        #expect(
            align("| Příliš | a |\n| - | - |\n| žluťoučký | b |‸")
                == "| Příliš    | a |\n| -         | - |\n| žluťoučký | b |‸")
        #expect(align("| e\u{301} | a |\n| --- | - |‸") == "| e\u{301}   | a |\n| --- | - |‸")
    }

    // MARK: Caret

    @Test func theCaretStaysInItsCell() {
        let table = "| a | bb |\n| --- | --- |\n| ccc | d |"
        #expect(align("| a | bb |\n| --- | --- |\n| cc‸c | d |") == "| a   | bb  |\n| --- | --- |\n| cc‸c | d   |")
        #expect(align("| a | bb |\n| --- | --- |\n| ccc | d‸ |") == "| a   | bb  |\n| --- | --- |\n| ccc | d‸   |")
        #expect(align("| a | bb |\n| -‸-- | --- |\n| ccc | d |") == "| a   | bb  |\n| -‸-- | --- |\n| ccc | d   |")
        // in the padding behind the text the caret goes to the end of the text
        #expect(align("| a ‸| bb |\n| --- | --- |\n| ccc | d |") == "| a‸   | bb  |\n| --- | --- |\n| ccc | d   |")
        // before the first pipe and after the table
        #expect(align("‸" + table)?.hasPrefix("‸| a ") == true)
    }

    @Test func aSelectionKeepsItsEnds() {
        #expect(
            align("| a | bb |\n| --- | --- |\n| ‹ccc | d› |")
                == "| a   | bb  |\n| --- | --- |\n| ‹ccc | d›   |")
        #expect(
            align("‹| a | bb |\n| --- | --- |\n| ccc | d |›")
                == "‹| a   | bb  |\n| --- | --- |\n| ccc | d   |›")
    }

    @Test func theWholeTableIsOneReplacement() throws {
        let input = Marked("x\n\n| a | bb |\n| --- | --- |\n| ccc | d‸ |\n\ny")
        let edit = try #require(TableAlign.edit(in: input.text as NSString, selection: input.selection))
        #expect(edit.range == NSRange(location: 3, length: 36))
        #expect(edit.applying(to: input.text) == "x\n\n| a   | bb  |\n| --- | --- |\n| ccc | d   |\n\ny")
    }

    // MARK: No table

    @Test(arguments: [
        "a | b\nc | d‸",
        "‸text without pipes",
        "| a | b |\n‸| c | d |",
        "```\n| a | b |\n| - | - |\n| ccc‸ | d |\n```",
        "> | a | b |\n> | - | - |\n> | ccc‸ | d |",
        "para | x‸\n| a | b |\n| - | - |\n| ccc | d |",
        "| a | b |\n| - |\n| ccc‸ | d |",
        "    | a | b |\n    | - | - |\n    | ccc‸ | d |",
        "| a | b |\n| - | - |\n\n| ccc‸ | d |",
    ])
    func noTable(marked: String) {
        #expect(align(marked) == nil)
    }

    @Test func aPipeInACodeSpanIsNoBoundary() {
        #expect(
            align("| a | b |\n| - | - |\n| `x|y` | z‸ |")
                == "| a     | b |\n| -     | - |\n| `x|y` | z‸ |")
        #expect(align("| a | b |\n| - | - |\n| ``x`|y`` | z‸ |")?.contains("| ``x`|y`` | z") == true)
        // a backtick without its pair is a plain character
        #expect(align("| a | b |\n| - | - |\n| `x | y‸ |")?.contains("| `x | y‸ |") == true)
    }

    @Test func aTableEndsAtAHeadingOrAListItem() {
        #expect(
            align("| a | bb |\n| - | - |\n| c | d‸ |\n# Section | Other")
                == "| a | bb |\n| - | -  |\n| c | d‸  |\n# Section | Other")
        #expect(align("| a | bb |\n| - | - |\n| c | d‸ |\n- x | y")?.hasSuffix("\n- x | y") == true)
        #expect(align("# Section | Other‸\n| a | b |\n| - | - |") == nil)
    }

    @Test func frontmatterIsNotATable() {
        #expect(align("---\nsample: |\n  a | b\n  - | -‸\n  cc | d\n---\nbody") == nil)
        #expect(align("---\ntitle: x\n---\n| a | bb |\n| - | - |\n| c | d‸ |")?.hasSuffix("| c | d‸  |") == true)
        // a line of dashes later in the note is no frontmatter
        #expect(align("text\n---\n| a | bb |\n| - | - |\n| c | d‸ |")?.hasSuffix("| c | d‸  |") == true)
    }

    @Test func aCaptionIsNoRow() {
        #expect(
            align("| a | bb |\n| - | - |\n| c | d‸ |\n[Left | Right]")
                == "| a | bb |\n| - | -  |\n| c | d‸  |\n[Left | Right]")
        #expect(
            align("[Left | Right][id]\n| a | bb |\n| - | - |\n| c | d‸ |")?.hasPrefix("[Left | Right][id]\n| a | bb |")
                == true)
        // a header that only starts with a bracket is a row
        #expect(align("[a] | [bbb]\n- | -\n1 | 2‸")?.hasPrefix("| [a] | [bbb] |") == true)
        #expect(align("[a] | [bbb]\n--|--\n1 | 2‸")?.hasPrefix("| [a] | [bbb] |") == true)
    }

    @Test func displayMathIsNoTable() {
        #expect(align("$$\na | b\n--- | ---\nx | y‸\n$$") == nil)
        #expect(align("$$\na | b\n--- | ---\nx | y‸\n$$\n| a | bb |\n| - | - |\n| c | d |") == nil)
        #expect(align("$$ x $$\n| a | bb |\n| - | - |\n| c | d‸ |")?.hasSuffix("| c | d‸  |") == true)
        // a `$$` that is never closed hides nothing
        #expect(align("$$ stray\n| a | bb |\n| - | - |\n| c | d‸ |")?.hasSuffix("| c | d‸  |") == true)
    }

    @Test func aSingleDashDelimiterWithoutOuterPipesIsATable() {
        #expect(align("a | bb‸\n- | -\nccc | d") == "| a   | bb‸ |\n| -   | -  |\n| ccc | d  |")
    }

    @Test func rawHTMLBlocksAreNoTable() {
        #expect(align("<pre>\na | bb\n-- | --\nccc | d‸\n</pre>") == nil)
        #expect(align("<div>\na | bb\n-- | --\nccc | d‸\n</div>") == nil)
        #expect(align("<!--\na | bb\n-- | --\nccc | d‸\n-->") == nil)
        // after the block the table is a table again
        #expect(align("<pre>x</pre>\n| a | bb |\n| - | - |\n| c | d‸ |")?.hasSuffix("| c | d‸  |") == true)
        #expect(align("<div>x</div>\n\n| a | bb |\n| - | - |\n| c | d‸ |")?.hasSuffix("| c | d‸  |") == true)
    }

    @Test func aPipeInACodeSpanOfTheHeaderKeepsTheTable() {
        #expect(align("| `a|b` | c |\n| --- | --- |\n| xxx | d |‸")?.hasPrefix("| `a|b` | c   |") == true)
        #expect(align("| `a|b` | c |\n| --- | --- |\n| xxx‸ | d |") != nil)
        #expect(align("| `a|b` | c |‸\n| --- | --- |\n| xxx | d |") != nil)
    }

    @Test func anHTMLTagInsideCodeOrFrontmatterOrMathOpensNoBlock() {
        let table = "| a | bb |\n| - | - |\n| c | d‸ |"
        #expect(align("```html\n<pre>\n```\n" + table)?.hasSuffix("| c | d‸  |") == true)
        #expect(align("---\nt: <pre>\n---\n" + table)?.hasSuffix("| c | d‸  |") == true)
        #expect(align("$$\n<pre>\n$$\n" + table)?.hasSuffix("| c | d‸  |") == true)
    }

    @Test func anInlineCommentInARowKeepsTheTable() {
        #expect(align("| a %%hidden%% | b |\n| --- | --- |\n| long text | d‸ |") != nil)
        #expect(align("| a %%hidden%%‸ | b |\n| --- | --- |\n| long text | d |") != nil)
    }

    @Test func anInlineCommentOnAnHTMLOpeningLineStillOpensTheBlock() {
        #expect(align("<pre> %%hidden%%\na | bb\n-- | --\nccc | d‸\n</pre>") == nil)
    }

    @Test func aLazyContinuationOfAQuoteOrListIsNoTable() {
        #expect(align("> quote\na | bb\n-- | --\nccc | d‸") == nil)
        #expect(align("- list\na | bb\n-- | --\nccc | d‸") == nil)
        // the header under a blank line is still found
        #expect(align("> quote\n\n| `a|b` | c |\n| --- | --- |\n| xxx | d‸ |") != nil)
    }

    @Test func aFenceInsideAnHTMLBlockDoesNotHideALaterOne() {
        #expect(align("<pre>\n```\n</pre>\n\n<pre>\n```\na | bb\n-- | --\nccc | d‸\n</pre>") == nil)
    }

    @Test func aLongRunOfBackslashesIsScannedInOnePass() {
        let run = String(repeating: "\\", count: 20_000)
        #expect(align("| a | b |\n| - | - |\n| \(run) x | y‸ |") != nil)
    }

    @Test func aRowWithALeadingEmptyCellIsKept() {
        #expect(
            align("| a | bb |\n| - | - |\n|| MARK |\n| c | d‸ |")
                == "| a | bb |\n| - | -  |\n|| MARK |\n| c | d‸  |")
        // the caret in the kept row stays where it is
        #expect(align("| a | bb |\n| - | - |\n||‸ MARK |\n| c | d |") != nil)
    }

    @Test func twoBackslashesBeforeAPipeEscapeItAsInThePreview() {
        #expect(
            align("| a | b |\n| - | - |\n| MARK\\\\| tail | x‸ |")
                == "| a            | b |\n| -            | - |\n| MARK\\\\| tail | x‸ |")
    }

    @Test func anUnmatchedMathOpenerKeepsTheFences() {
        #expect(align("$$ stray\n\n```\n| a | bb |\n| - | - |\n| ccc | d‸ |\n```") == nil)
    }

    @Test func aMultilineRowIsLeftAlone() {
        #expect(align("| a | b |\n| - | - |\n| first | x |\\\n| second | y‸ |") == nil)
    }

    @Test func theEmptyLineAfterTheTableIsNoTable() {
        #expect(align("| a | bb |\n| - | - |\n‸") == nil)
        #expect(align("| a | bb |\n| - | - |‸\n") != nil)
    }

    @Test func aTableAfterAFenceIsStillOne() {
        #expect(
            align("```\ncode\n```\n| a | bb |\n| - | - |\n| c | d‸ |")
                == "```\ncode\n```\n| a | bb |\n| - | -  |\n| c | d‸  |")
    }
}

@MainActor @Suite struct TableAlignSessionTests {
    @Test func theSessionAppliesItAsOneCommand() {
        let (session, buffer, _, _) = makeSession("")
        buffer.text = "| a | bb |\n| - | - |\n| ccc | d |"
        #expect(session.alignTable())
        #expect(buffer.text == "| a   | bb |\n| -   | -  |\n| ccc | d  |")
        #expect(!session.alignTable())
    }
}
