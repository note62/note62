import Testing

@testable import MarkdownKit

/// How many containers (quotes, list items) are open after each line.
private func depths(_ text: String) -> [Int] { MarkdownTokenizer(text).lineInfos.map(\.stackDepth) }

// MARK: Lazy continuation lines

@Test func aLazyLineKeepsTheContainersOpen() {
    // The paragraph of a quote or a list item goes on in a line that has no marker or indentation.
    #expect(depths("> a\nb\n") == [1, 1])
    #expect(depths("- a\nb\n") == [1, 1])
    #expect(depths("> - a\nb\n") == [2, 2])
    #expect(depths("> > a\n> b\nc\n") == [2, 2, 2])
    // The next marked line still belongs to the quote, an indented one to the item.
    #expect(depths("- a\nb\n  c\n") == [1, 1, 1])
    // A blank line ends a quote, but not a list item.
    #expect(depths("> a\nb\n\nc\n") == [1, 1, 0, 0])
    #expect(depths("- a\nb\n\n  c\n") == [1, 1, 1, 1])
    #expect(depths("- a\nb\n\nc\n") == [1, 1, 1, 0])
}

@Test func aLazyLineIsPlainParagraphText() {
    // `===` is not a setext underline of a paragraph in a quote that it does not continue.
    #expect(texts("> foo\nbar\n===\n", .headingMarker).isEmpty)
    #expect(texts("> foo\n===\n", .headingMarker).isEmpty)
    #expect(texts("> foo\n> bar\n> ===\n", .headingMarker) == ["==="])
    // Inline elements and tags are read in it.
    #expect(texts("> a\nb #tag and `c`\n", .tag) == ["#tag"])
    #expect(texts("- a\nb **c**\n", .strong).count == 1)
    // Indented four columns or more it is still text and not indented code (it cannot interrupt a paragraph).
    #expect(texts("> a\n        b\n", .indentedCode).isEmpty)
    #expect(depths("> a\n        b\n") == [1, 1])
}

@Test func aLineThatStartsABlockIsNotLazy() {
    #expect(depths("> a\n> b\n# H\n") == [1, 1, 0])
    #expect(depths("> a\n---\n") == [1, 0])
    #expect(depths("> a\n```\ncode\n```\n") == [1, 0, 0, 0])
    #expect(depths("> a\n$$\nx\n$$\n") == [1, 0, 0, 0])
    #expect(depths("> a\n[^1]: note\n") == [1, 0])
    // A list item or a quote starts a block, an empty or a numbered one too: the paragraph that it would
    // interrupt is inside a container that the line does not continue.
    #expect(depths("> a\n- b\n") == [1, 1])
    #expect(texts("> a\n- b\n", .quote).count == 1)
    #expect(texts("> a\n- b\n", .listMarker) == ["-"])
    #expect(texts("> a\n-\n", .listMarker) == ["-"])
    #expect(texts("> a\n7. b\n", .listMarker) == ["7."])
    #expect(depths("- a\n> b\n") == [1, 1])
    #expect(texts("- a\n> b\n", .quoteMarker) == [">"])
    // After a heading, a fence, a blank line or a table there is no paragraph to continue.
    #expect(depths("> # H\nb\n") == [1, 0])
    #expect(depths("> ```\nx\n") == [1, 0])
    #expect(depths("> | a | b |\n> | - | - |\nb\n") == [1, 1, 0])
}

@Test func aLazyLineDoesNotChangeWhatTheLinesAroundItAre() {
    // The callout and the block ID cover the lazy line (as the quote of the preview does).
    let document = MarkdownDocument("> [!note] A\n> body\nlazy\n\ntext\n")
    #expect(document.callouts.map(\.location.lines) == [0...2])
    #expect(MarkdownDocument("- a\nb ^id\n").blockIDs.map(\.blockLines) == [0...1])
    // A task before a lazy line stays one, and the line is part of it.
    #expect(texts("- [ ] a\nlazy\n- [ ] b\n", .taskCheckbox(.open)).count == 2)
    #expect(texts("- [ ] a\n  - [ ] b\nlazy\n- [ ] c\n", .taskCheckbox(.open)).count == 3)
}

// MARK: List markers

@Test func aParenthesisIsAListDelimiter() {
    #expect(texts("1) a\n2) b\n", .listMarker) == ["1)", "2)"])
    #expect(texts("10) foo\n    - bar\n", .listMarker) == ["10)", "-"])
    // The content column of `10) ` is four: three spaces are not enough to nest.
    #expect(depths("10) foo\n    - bar\n") == [1, 2])
    #expect(depths("10) foo\n   - bar\n") == [1, 1])
    #expect(texts("1) [ ] task\n2) [x] done\n", .taskCheckbox(.open)).count == 1)
    #expect(texts("1) [ ] task\n2) [x] done\n", .taskCheckbox(.done)).count == 1)
    // Ten digits are not a marker, a `)` needs a space after it.
    #expect(texts("1234567890) a\n", .listMarker).isEmpty)
    #expect(texts("1)a\n", .listMarker).isEmpty)
    #expect(texts("(1) a\n", .listMarker).isEmpty)
}

@Test func anOrderedListThatDoesNotStartWithOneCannotInterruptAParagraph() {
    #expect(texts("The number is\n14. The doors\n", .listMarker).isEmpty)
    #expect(texts("The number is\n1. The doors\n", .listMarker) == ["1."])
    #expect(texts("The number is\n01. The doors\n", .listMarker) == ["01."])
    #expect(texts("The number is\n- The doors\n", .listMarker) == ["-"])
    // After a blank line, a heading or another list item it starts a list.
    #expect(texts("The number is\n\n14. The doors\n", .listMarker) == ["14."])
    #expect(texts("# H\n14. The doors\n", .listMarker) == ["14."])
    #expect(texts("- a\n\n  14. b\n", .listMarker) == ["-", "14."])
    #expect(texts("- a\n  14. b\n", .listMarker) == ["-"])
    // A line that does not continue the container around the paragraph starts a list of its own.
    #expect(texts("> a\n14. b\n", .listMarker) == ["14."])
    #expect(texts("- a\n2. b\n", .listMarker) == ["-", "2."])
    // In a quote the paragraph is the quote's.
    #expect(texts("> a\n> 14. b\n", .listMarker).isEmpty)
}

@Test func listContentIsRelativeToItsContainer() {
    // The quote markers are not as wide in the second line: the item still continues, it is not indented code.
    #expect(texts("   > > 1.  one\n>>\n>>     two\n", .indentedCode).isEmpty)
    #expect(depths("   > > 1.  one\n>>\n>>     two\n") == [3, 3, 3])
    #expect(texts("> 1.  one\n>\n>     two\n", .indentedCode).isEmpty)
    #expect(depths("> 1.  one\n>\n>    two\n") == [2, 2, 1])
    // An item with more than four spaces after its marker has its content one column after it, so it starts
    // with indented code.
    #expect(texts("> -     code\n>   more\n", .indentedCode) == ["    code\n"])
    // Nested items: the second needs to be indented relative to the first one's content.
    #expect(depths("- a\n  - b\n    c\n") == [1, 2, 2])
    #expect(depths("> - a\n>   - b\n>     c\n") == [2, 3, 3])
}

@Test func codeBlocksOfDifferentContainersAreNotJoined() {
    #expect(texts(">     foo\n    bar\n", .indentedCode) == ["    foo\n", "    bar\n"])
    #expect(depths(">     foo\n    bar\n") == [1, 0])
}

// MARK: Editing

@Test func editsAroundLazyLinesGiveTheTokensOfAFullPass() {
    let text = "> a\nb\nc\n> d\n\n- e\nf\n  g\n"
    var tokenizer = MarkdownTokenizer(text)
    var current = text
    // Turn a lazy line into a line that starts a block and back, and move the blank line.
    let edits: [(Range<Int>, String)] = [
        (4..<5, "- "), (4..<6, "b"), (4..<4, "\n"), (4..<5, ""), (0..<0, "1) "), (0..<3, ""),
    ]
    for (range, replacement) in edits {
        tokenizer.replace(range, with: replacement)
        current = applying((range, replacement), to: current)
        let fresh = MarkdownTokenizer(current)
        let context = "after \(range) \(replacement.debugDescription): \(current.debugDescription)"
        #expect(tokenizer.tokens == fresh.tokens, "\(context)")
        #expect(tokenizer.lineInfos.map(\.stackDepth) == fresh.lineInfos.map(\.stackDepth), "\(context)")
    }
}

@Test func aLazyLineNeverStartsATable() {
    // The delimiter row is lazy text, so the line before it is no header either.
    #expect(texts("> a | b\n| - | - |\n", .tableHeader).isEmpty)
    #expect(texts("> a | b\n| - | - |\n", .tableDelimiter).isEmpty)
    #expect(depths("> a | b\n| - | - |\n") == [1, 1])
    // With the marker it is a table of the quote.
    #expect(texts("> a | b\n> | - | - |\n", .tableHeader).count == 1)
    // A lazy line cannot be a header of a table that follows it either.
    #expect(texts("> a\nb | c\n> | - | - |\n", .tableHeader).isEmpty)
    // A table body is no paragraph a line without a marker can continue.
    #expect(depths("> | a | b |\n> | - | - |\nx\n") == [1, 1, 0])
}
