import Testing

@testable import MarkdownKit

// MARK: Frontmatter, headings, code

@Test func frontmatterOnlyAtTheStart() {
    #expect(texts("---\ntags: [a]\n---\ntext\n", .frontmatterDelimiter) == ["---", "---"])
    #expect(texts("---\ntags: [a]\n---\n", .frontmatterKey) == ["tags:"])
    // Not at the start: a thematic break.
    #expect(texts("text\n---\na: b\n---\n", .frontmatterDelimiter).isEmpty)
    // Not closed: plain text (a thematic break and a paragraph).
    #expect(texts("---\na: b\n# H\n", .frontmatterDelimiter).isEmpty)
    #expect(texts("---\na: b\n# H\n", .thematicBreak) == ["---\n"])
    #expect(texts("---\na: b\n# H\n", .headingMarker) == ["#"])
    // `...` closes it too; the body is not parsed as markdown.
    #expect(texts("---\n# not heading\n...\n# heading\n", .headingMarker) == ["#"])
    // A BOM in front of the first line is ignored.
    #expect(texts("\u{FEFF}---\na: b\n---\n", .frontmatterDelimiter) == ["---", "---"])
}

@Test func headings() {
    #expect(texts("# One\n## Two ##\n####### Seven\n#NoSpace\n    # indented code\n", .headingMarker) == ["#", "##"])
    #expect(kinds("### H", of: "### H").contains(.heading(level: 3)))
    // `#tag` without a space is a tag, not a heading.
    #expect(texts("#NoSpace\n", .tag) == ["#NoSpace"])
    #expect(texts("# Title #tag\n", .tag) == ["#tag"])
}

@Test func fencedCode() {
    let note = "```swift {x}\nlet a = 1 // #no\n```\nafter #yes\n"
    #expect(texts(note, .codeLanguage) == ["swift"])
    #expect(texts(note, .codeFence) == ["```", "```"])
    #expect(texts(note, .codeBlock) == ["```swift {x}\n", "let a = 1 // #no\n", "```\n"])
    #expect(texts(note, .tag) == ["#yes"])
    // A longer fence is not closed by a shorter one; tildes and backticks do not mix.
    let nested = "````\n```\n#in\n~~~\n````\n#out\n"
    #expect(texts(nested, .tag) == ["#out"])
    // The info string of a backtick fence cannot contain a backtick: this is inline code.
    #expect(texts("```a`b\n#tag\n", .codeFence).isEmpty)
    #expect(texts("~~~a`b\n#tag\n~~~\n", .tag).isEmpty)
    // Unclosed fence: everything to the end of the document.
    #expect(texts("```\n#a\n#b", .tag).isEmpty)
    // Closing fence needs the same character, at least the same length, and no text.
    #expect(texts("```\n``` x\n#a\n```\n#b\n", .tag) == ["#b"])
    #expect(texts("~~~\n```\n#a\n~~~\n#b\n", .tag) == ["#b"])
}

@Test func fenceInContainers() {
    // After a list marker; ends with the item.
    let item = "- ```\n  #in\nnot indented #out\n"
    #expect(texts(item, .tag) == ["#out"])
    // In a quote; ends with the quote.
    let quote = "> ```\n> #in\n#out\n"
    #expect(texts(quote, .tag) == ["#out"])
    #expect(texts("> ```\n> #in\n> ```\n> #q\n", .tag) == ["#q"])
    // A fence opened in a nested item ends when that item ends but the outer item goes on.
    let nested = "- a\n  - ```\n    #in\n  #outer-item\n"
    #expect(texts(nested, .tag) == ["#outer-item"])
}

@Test func indentedCode() {
    #expect(texts("    code #no\n\ntext #yes\n", .tag) == ["#yes"])
    #expect(texts("    code\n\ttab code #no\n", .indentedCode).count == 2)
    // After a paragraph it is a continuation, not code.
    #expect(texts("text\n    more #yes\n", .tag) == ["#yes"])
    // Inside a list item, relative to its content.
    #expect(texts("- item\n\n      code #no\n\n  para #yes\n", .tag) == ["#yes"])
    // Tab indentation counts to the next multiple of 4.
    #expect(texts("\tcode #no\n", .tag).isEmpty)
    #expect(texts("  \t#no\n", .tag).isEmpty)
}

@Test func thematicBreaksAreNotLists() {
    #expect(texts("* * *\n- - -\n___\n", .thematicBreak).count == 3)
    #expect(texts("* * *\n- - -\n", .listMarker).isEmpty)
    #expect(texts("- a\n- b\n", .listMarker) == ["-", "-"])
}

// MARK: Quotes, callouts, lists, tasks

@Test func quotesAndCallouts() {
    let note = "> [!warning]- Pozor\n> text\n\n> plain quote\n> [!tip] not first\n"
    #expect(texts(note, .calloutMarker) == ["[!warning]-"])
    #expect(texts(note, .callout) == ["> [!warning]- Pozor\n", "> text\n"])
    #expect(texts(note, .quote) == ["> plain quote\n", "> [!tip] not first\n"])
    #expect(texts("> a\n> > b\n", .quoteMarker) == [">", ">", ">"])
    #expect(texts("> [!note]\n> > [!tip]\n", .calloutMarker) == ["[!note]", "[!tip]"])
    #expect(texts("> [!own name] x\n", .calloutMarker) == ["[!own name]"])
    #expect(texts("> [!unclosed x\n", .calloutMarker).isEmpty)
    // Without a space after `>`.
    #expect(texts(">#tag\n", .tag) == ["#tag"])
}

@Test func tasks() {
    let note = "- [ ] a\n* [@] b\n+ [x] c\n1. [X] d\n- [-] e\n- [~] f\n- [y] no\n- [ ]no\n-  [ ]   spaced\n- [ ]\n"
    let states = MarkdownTokenizer(note).tokens.compactMap { token -> TaskMarkerState? in
        if case .taskCheckbox(let state) = token.kind { return state }
        return nil
    }
    #expect(states == [.open, .inProgress, .done, .done, .cancelled, .postponed, .open, .open])
    #expect(texts(note, .taskCheckbox(.cancelled)) == ["[-]"])
    #expect(texts(note, .taskCheckbox(.postponed)) == ["[~]"])
    // Tasks in quotes and callouts; sub-tasks; not after a second marker.
    #expect(texts("> - [ ] q\n- a\n  - [x] sub\n", .taskCheckbox(.open)) == ["[ ]"])
    #expect(texts("- - [ ] nested\n", .taskCheckbox(.open)).isEmpty)
    // Not in code or comments.
    #expect(texts("```\n- [ ] a\n```\n    - [ ] b\n%%\n- [ ] c\n%%\n", .taskCheckbox(.open)).isEmpty)
}

@Test func priorityOnlyInTasks() {
    #expect(texts("- [ ] a !! b\n", .priority(level: 2)) == ["!!"])
    #expect(texts("- [ ] hurá! a!b !!!! x\n", .priority(level: 1)).isEmpty)
    #expect(texts("- [ ] ! first !!! second\n", .priority(level: 3)).isEmpty)  // the first one counts
    #expect(texts("- [ ] ! first !!! second\n", .priority(level: 1)) == ["!"])
    #expect(texts("plain !! text\n", .priority(level: 2)).isEmpty)
    #expect(texts("- [ ] `!!` [x](!!) ![[!!]]\n", .priority(level: 2)).isEmpty)
}

// MARK: Comments

@Test func multilineComments() {
    let note = "a %% x\n- [ ] #hidden\n%% b #shown\n%%\nc\n"
    // Parity: opened, closed (and text), opened, never closed => the last `%%` is plain text.
    #expect(texts(note, .tag) == ["#shown"])
    #expect(texts("%%\n#a\n%% x %%\n#b\n%%\n#c\n", .tag) == ["#c"])
    // An unclosed comment is plain text, also for what follows.
    #expect(texts("a %% x\n#t\n", .tag) == ["#t"])
    #expect(texts("a %% x\n#t\n", .comment).isEmpty)
    // Markers inside code do not count.
    #expect(texts("`%%` #t\n", .tag) == ["#t"])
    #expect(texts("%% in `%%` #c %%\n", .comment) == ["%% in `%%` #c %%"])
    // Not in fenced code.
    #expect(texts("```\n%%\n```\n#t\n", .tag) == ["#t"])
}

// MARK: Tables

@Test func tables() {
    let note = "| A | B |\n| --- | :-: |\n| 1 | 2 |\n| 3 |\n\nafter | not row\n"
    #expect(texts(note, .tableHeader) == ["| A | B |\n"])
    #expect(texts(note, .tableDelimiter) == ["| --- | :-: |\n"])
    #expect(texts(note, .tableRow) == ["| 1 | 2 |\n", "| 3 |\n"])
    #expect(texts(note, .tableSeparator).count == 3 + 3 + 3 + 2)
    // Header and delimiter must have the same number of cells.
    #expect(texts("| A | B |\n| --- |\n", .tableHeader).isEmpty)
    // Without a pipe in the delimiter row, or without a pipe in the header, it is not a table.
    #expect(texts("A\n---\n", .tableHeader).isEmpty)
    #expect(texts("A | B\n--- | ---\n", .tableHeader) == ["A | B\n"])
    #expect(texts("| A |\n| --- |\n| x |\n", .tableRow) == ["| x |\n"])
    // Escaped pipes and pipes in wikilinks are not separators.
    #expect(texts("| a \\| b | [[X\\|y]] |\n| - | - |\n", .tableSeparator).count == 3 + 3)
    // A table inside a quote and a list item.
    #expect(texts("> | A |\n> | - |\n> | x |\n", .tableRow) == ["| x |\n"])
    #expect(texts("- | A |\n  | - |\n  | x |\n", .tableRow) == ["| x |\n"])
    // It ends at a blank line, a heading and a fence.
    #expect(texts("| A |\n| - |\n| x |\n# H\n| y |\n", .tableRow) == ["| x |\n"])
    // Inline elements inside cells.
    #expect(texts("| **b** | #t |\n| - | - |\n", .tag) == ["#t"])
}

// MARK: Misc blocks

@Test func tocAndBlockIDs() {
    #expect(texts("${toc}\n", .toc) == ["${toc}"])
    #expect(texts("text ${toc}\n${toc} x\n`${toc}`\n", .toc).isEmpty)
    #expect(texts("para ^id1\n\nnext\n", .blockID) == ["^id1"])
    #expect(texts("para ^id1\nmore text\n", .blockID).isEmpty)  // not at the end of the block
    #expect(texts("- item ^a-1\n- next\n", .blockID) == ["^a-1"])
    #expect(texts("- [ ] task ^t1", .blockID) == ["^t1"])
    #expect(texts("text^id\n", .blockID).isEmpty)
    #expect(texts("`x ^id`\n", .blockID).isEmpty)
    #expect(texts("[x](a ^id)\n", .blockID).isEmpty)
    #expect(texts("%% a ^id %%\n", .blockID).isEmpty)
    #expect(texts("a ^ä\n", .blockID).isEmpty)
}

@Test func lineEndings() {
    let lf = "# H\n- [ ] a #t\n\n```\ncode\n```\n"
    for ending in ["\r\n", "\r"] {
        let other = lf.replacingOccurrences(of: "\n", with: ending)
        let a = MarkdownTokenizer(lf).tokens.map(\.kind)
        let b = MarkdownTokenizer(other).tokens.map(\.kind)
        #expect(a == b)
    }
    #expect(texts("a\r\nb #t\r\n", .tag) == ["#t"])
    #expect(MarkdownTokenizer("").tokens.isEmpty)
    #expect(MarkdownTokenizer("\n\n").tokens.isEmpty)
}

@Test func moreContainerEdgeCases() {
    // A closing fence indented four columns or more is code, not a fence.
    #expect(texts("```\n    ```\n#in\n```\n#out\n", .tag) == ["#out"])
    // A comment inside a quote; the quote ends, the comment goes on.
    #expect(texts("> %%\n> hidden #t\n> %%\n#shown\n", .tag) == ["#shown"])
    #expect(texts("> a %% x\nplain #hidden\n%% b\n#shown\n", .tag) == ["#shown"])
    // Tabs: after a list marker and as indentation of a nested item.
    #expect(texts("-\t[ ] tab task\n", .taskCheckbox(.open)) == ["[ ]"])
    #expect(texts("- a\n\t- [ ] nested by tab\n", .taskCheckbox(.open)) == ["[ ]"])
    // Lazy continuation is not supported (same subset as TasksKit): the line leaves the quote.
    #expect(texts("> a\nb #t\n", .quote) == ["> a\n"])
    // An empty item does not interrupt a paragraph; a non-empty one does.
    #expect(texts("text\n-\nmore\n", .listMarker).isEmpty)
    #expect(texts("text\n- item\n", .listMarker) == ["-"])
    // Very long lines get no inline tokens but do not break anything.
    let long = String(repeating: "word #tag ", count: 3000)
    #expect(texts("# H\n" + long + "\n", .tag).isEmpty)
    #expect(texts("# H\n" + long + "\n- [ ] x #t\n", .tag) == ["#t"])
}

@Test func unicodeNormalization() {
    // The same tag spelled composed and decomposed is found either way.
    #expect(texts("#caf\u{E9} #cafe\u{301}", .tag) == ["#caf\u{E9}", "#cafe\u{301}"])
    #expect(texts("\u{E9}\u{301} **\u{E9}**", .strong) == ["**\u{E9}**"])
}

@Test func blockIDProbeSeesTheParagraph() {
    // An indented line after a paragraph continues it: the ID is not at the end of the block.
    #expect(texts("text ^id\n    continued\n", .blockID).isEmpty)
    #expect(texts("text ^id\n\n    code\n", .blockID) == ["^id"])
}

@Test func escapedBackticksDoNotHideComments() {
    #expect(texts("\\` %% #hidden %% `\n", .tag).isEmpty)
    #expect(texts("\\` %% #hidden %% `\n", .comment) == ["%% #hidden %%"])
    #expect(texts("`%%` #t\n", .tag) == ["#t"])
}
