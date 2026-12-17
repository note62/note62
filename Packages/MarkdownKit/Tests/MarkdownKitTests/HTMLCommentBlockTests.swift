import Testing

@testable import MarkdownKit

// The HTML comment block `<!-- … -->` (HTML block type 2 of CommonMark): the lines are one comment, nothing in
// them is Markdown. The same inputs are compared with markdown-it in `note62-extras.json`.

private let tableNote = "<!-- table\n-\ndate\nmoney(CZK), sum\n-->\n| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |\n"

@Test func commentAboveATableHidesItsLines() {
    #expect(texts(tableNote, .headingMarker).isEmpty)
    #expect(texts(tableNote, .listMarker).isEmpty)
    #expect(texts(tableNote, .comment).count == 5)
    #expect(texts(tableNote, .tableHeader).count == 1)
    #expect(texts(tableNote, .tableRow).count == 1)
    let note = MarkdownDocument(tableNote)
    #expect(note.comments.isEmpty)
    #expect(note.headings.isEmpty)
}

@Test func nothingInsideTheCommentIsRead() {
    let text = "<!-- c\n- [ ] task #tag [[Link]] [a](b) **bold**\n# heading\n-->\nafter #real\n"
    let note = MarkdownDocument(text)
    #expect(note.tags.map(\.name) == ["real"])
    #expect(note.links.isEmpty)
    #expect(note.headings.isEmpty)
    #expect(note.taskLines.isEmpty)
    #expect(texts(text, .taskCheckbox(.open)).isEmpty)
}

@Test func oneLineAndTextAfterTheEnd() {
    #expect(texts("<!-- a -->\n# H\n", .headingMarker) == ["#"])
    // The rest of the end line belongs to the block.
    let text = "<!-- a --> **b** [c](d) #tag\n\n# H\n"
    #expect(texts(text, .strong).isEmpty)
    #expect(texts(text, .tag).isEmpty)
    #expect(texts(text, .headingMarker) == ["#"])
    // `<!-->` ends on its own line.
    #expect(texts("<!-->\n# H\n", .headingMarker) == ["#"])
}

@Test func unclosedCommentRunsToTheEnd() {
    let text = "<!-- open\n# H\n- [ ] x\n- item\n"
    #expect(texts(text, .headingMarker).isEmpty)
    #expect(texts(text, .listMarker).isEmpty)
    #expect(MarkdownDocument(text).taskLines.isEmpty)
}

@Test func commentInterruptsAParagraphAndIsNotAnUnderline() {
    // The `-` is no setext underline of `Paragraph`: it is inside the comment.
    let text = "Paragraph\n<!--\n-\n-->\nafter\n"
    #expect(texts(text, .headingMarker).isEmpty)
    #expect(MarkdownDocument(text).headings.isEmpty)
    // Indented by four spaces below a paragraph it is a lazy line, by four spaces alone it is code.
    #expect(texts("    <!-- x\n# H\n", .headingMarker) == ["#"])
    #expect(texts("    <!-- x\n", .comment).isEmpty)
    // A comment that does not start the line is an inline one and ends where `-->` is.
    #expect(texts("Text <!-- x\n# H\n", .headingMarker) == ["#"])
}

@Test func commentEndsWithItsContainer() {
    let quoted = "> <!-- in a quote\n> - [ ] x\n\n- [ ] real\n"
    #expect(MarkdownDocument(quoted).taskLines.count == 1)
    #expect(texts(quoted, .comment).count == 2)
    let item = "- item\n  <!-- in an item\n  - [ ] x\n\n  more\n  -->\n- [ ] real\n"
    #expect(MarkdownDocument(item).taskLines.count == 1)
    #expect(texts(item, .listMarker).count == 2)
}

@Test func hiddenCommentsAreNotTheHTMLOnes() {
    let note = MarkdownDocument("<!-- a\nb -->\n\n%% hidden %%\n")
    #expect(note.comments.map(\.text) == [" hidden "])
}

@Test func commentAfterADefinitionOpenerIsNotItsDestination() {
    for opener in ["[ref]:", "[ref]: /url"] {
        let note = MarkdownDocument(opener + "\n<!--note>\n- [ ] phantom\n-->\n- [ ] real\n")
        #expect(note.taskLines.count == 1)
    }
}

@Test func percentMarkersInsideTheCommentAreNothing() {
    // The `%%` neither opens a hidden comment nor is left unclosed.
    let text = "<!-- a %% b\n-->\n# H\n"
    #expect(texts(text, .headingMarker) == ["#"])
    #expect(MarkdownDocument(text).comments.isEmpty)
}
