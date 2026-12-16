import Foundation
import Testing

@testable import MarkdownKit

// MARK: Headings

@Test func headingsHaveLevelTextAndPosition() {
    let note = MarkdownDocument("# Jedna\n## Dvě ##\n###### Šest\n####### Sedm\n#Bez mezery\n#\n")
    #expect(note.headings.map(\.level) == [1, 2, 6, 1])
    #expect(note.headings.map(\.text) == ["Jedna", "Dvě", "Šest", ""])
    #expect(note.headings.map(\.location.line) == [0, 1, 2, 5])
    #expect(note.headings[0].location.range == 0..<7)
    #expect(note.substring(note.headings[1].textRange) == "Dvě")
    // `#Bez` is a tag, not a heading; seven `#` are not a heading either.
    #expect(note.tags.map(\.name) == ["Bez"])
}

@Test func headingClosingSequence() {
    func text(_ source: String) -> String? { MarkdownDocument(source).headings.first?.text }
    #expect(text("# Název #") == "Název")
    #expect(text("# Název ###   ") == "Název")
    #expect(text("# C# je jazyk") == "C# je jazyk")
    #expect(text("# Název#") == "Název#")
    #expect(text("# Název \\#") == "Název \\#")
    #expect(text("#   ") == "")
    #expect(text("# #") == "")
    #expect(text("#\tTab") == "Tab")
    #expect(text("   ## Odsazený") == "Odsazený")
}

@Test func headingsInContainersButNotInCodeOrComments() {
    let note = MarkdownDocument(
        "> # V citaci\n- # V položce\n```\n# kód\n```\n%% # skrytý %%\n    # odsazený kód\n\n# Poslední\n")
    #expect(note.headings.map(\.text) == ["V citaci", "V položce", "Poslední"])
    #expect(note.headings[0].location.range == 0..<12)
    // A frontmatter line is not a heading.
    #expect(MarkdownDocument("---\n# komentář\n---\n# H\n").headings.map(\.text) == ["H"])
    #expect(MarkdownDocument("# Nadpis %% skrytý %%\n").headings.first?.text == "Nadpis %% skrytý %%")
}

@Test func headingsWithEveryLineEnding() {
    for ending in ["\n", "\r\n", "\r"] {
        let note = MarkdownDocument("# A\(ending)text\(ending)## B\(ending)")
        #expect(note.headings.map(\.text) == ["A", "B"], "\(ending.debugDescription)")
        #expect(note.headings.map(\.location.line) == [0, 2])
        #expect(note.substring(note.headings[1].location.range) == "## B")
    }
}

// MARK: Tags

@Test func tagsFollowTheRulesOfDocs02() {
    let text = """
        Text #kolo a #servis-kola #servis_kola #q4 #oblast/dilna/naradi #údržba #Zahrada.
        #na-zacatku
        - položka #v-seznamu
        > #v-citaci
        Neplatné: #2026 #1abc # a C# a#b ## `#v-kodu` #ff0000 #1f6feb #fff #FFF #abc123 #face #dead #00ff00ff
        URL https://example.com/a#sekce a [odkaz](https://example.com/#kotva) a [[Tagy#Platné]]
        %% #skryty %% #konec-vety. #s-dvojteckou: #s-carkou, dal
        """
    let tags = MarkdownDocument(text).tags.map(\.name)
    #expect(
        tags == [
            "kolo", "servis-kola", "servis_kola", "q4", "oblast/dilna/naradi", "údržba", "Zahrada", "na-zacatku",
            "v-seznamu", "v-citaci", "fff", "FFF", "face", "dead", "konec-vety", "s-carkou",
        ])
}

@Test func tagsAreNotInCodeURLsOrLinks() {
    func names(_ text: String) -> [String] { MarkdownDocument(text).tags.map(\.name) }
    #expect(names("```\n#tag\n```\n").isEmpty)
    #expect(names("~~~\n#tag\n~~~\n#ano").elementsEqual(["ano"]))
    #expect(names("    #kód odsazený\n").isEmpty)
    #expect(names("`#tag` ``#tag`` #ano") == ["ano"])
    #expect(names("<https://e.com/#a> https://e.com/#b www.e.com/#c") == [])
    #expect(names("[text #tag](https://e.com) a [[Poznámka#Nadpis|#alias]]").isEmpty)
    #expect(names("![[a.png#page=3]] ![x #y](z.png)").isEmpty)
    #expect(names("%% #a\n#b\n%% #c") == ["c"])
    #expect(names("$#x$ and #ano") == ["ano"])
    #expect(names("[badge #x]{.badge .green} #ano") == ["ano"])
    #expect(names("\\#neni #je").contains("je"))
}

@Test func tagsKeyNormalizationAndHierarchy() throws {
    let note = MarkdownDocument("#Zahrada #zahrada #oblast/dilna/naradi #Uda\u{0302}lost #U\u{0302}dalost\n")
    #expect(note.tags[0].key == note.tags[1].key && note.tags[0].name != note.tags[1].name)
    #expect(note.tags[2].components == ["oblast", "dilna", "naradi"])
    // Decomposed and precomposed letters are the same tag.
    #expect(note.tags[3].name == "Ud\u{00E2}lost")
    #expect(note.tags[4].name == "\u{00DB}dalost")
    let decomposed = MarkdownDocument("#u\u{0308}dr\u{017E}ba a #\u{00FC}dr\u{017E}ba")
    #expect(decomposed.tags.count == 2 && decomposed.tags[0].name == decomposed.tags[1].name)
    #expect(decomposed.tags[0].location.range == 0..<8)
    // A combining mark right after `#` does not start a tag.
    #expect(MarkdownDocument("#\u{0301}a").tags.isEmpty)
}

@Test func tagPositions() {
    let note = MarkdownDocument("😀 #tag\n- [ ] úkol #druhý @2026-12-11\n")
    #expect(note.tags.map(\.location.range) == [3..<7, 19..<25])
    #expect(note.tags.map(\.location.line) == [0, 1])
    #expect(note.tags[1].location.column == 11)
}

// MARK: Block IDs

@Test func blockIDsAtTheEndOfABlock() {
    let note = MarkdownDocument(
        """
        Odstavec ^odstavec

        První řádek
        druhý řádek ^dva-radky

        - položka ^polozka
        - další
        - [ ] úkol ^ukol
        > citace ^citace
        # Nadpis ^nadpis
        Text ^id uprostřed
        ^sam
        """)
    #expect(note.blockIDs.map(\.id) == ["odstavec", "dva-radky", "polozka", "ukol", "citace", "sam"])
    #expect(note.blockIDs.map(\.location.line) == [0, 3, 5, 7, 8, 11])
    #expect(note.blockIDs[0].blockLines == 0...0)
    #expect(note.blockIDs[1].blockLines == 2...3)
    #expect(note.blockIDs[2].blockLines == 5...5)
    #expect(note.blockIDs[4].blockLines == 8...8)
    #expect(note.blockIDs[0].location.range == 9..<18)
}

@Test func blockIDsOfMultiLineListItemsAndParagraphs() {
    let note = MarkdownDocument("- první\n  pokračování ^polozka\n- druhá\n\nText\n> Citace\n> druhý ^q\n")
    #expect(note.blockIDs.map(\.id) == ["polozka", "q"])
    #expect(note.blockIDs[0].blockLines == 0...1)
    #expect(note.blockIDs[1].blockLines == 5...6)
}

@Test func blockIDsAreNotInCodeCommentsOrMiddle() {
    func ids(_ text: String) -> [String] { MarkdownDocument(text).blockIDs.map(\.id) }
    #expect(ids("```\ntext ^id\n```\n").isEmpty)
    #expect(ids("`^id`").isEmpty)
    #expect(ids("%% text ^id %%").isEmpty)
    #expect(ids("[[A#^id]]").isEmpty && ids("[a](b.md#^id)").isEmpty)
    #expect(ids("text ^id more").isEmpty && ids("text^id").isEmpty)
    #expect(ids("text ^id   ") == ["id"])
    #expect(ids("text ^id-1_x").isEmpty)
    #expect(ids("a ^b ^c") == ["c"])
}

// MARK: Callouts

@Test func calloutsHaveTypeFoldTitleAndLines() throws {
    let text = """
        > [!warning] Pozor
        > Text calloutu.

        > [!tip]- Sbalený callout
        > Obsah.
        > Další řádek.

        > [!note]+
        > Rozbalený bez názvu.
        """
    let note = MarkdownDocument(text)
    try #require(note.callouts.count == 3)
    let warning = note.callouts[0]
    #expect(warning.type == "warning" && warning.canonicalType == "warning" && warning.isKnownType)
    #expect(warning.fold == .notFoldable && warning.title == "Pozor")
    #expect(warning.location.lines == 0...1 && warning.location.range == 0..<35)
    let tip = note.callouts[1]
    #expect(tip.type == "tip" && tip.fold == .collapsed && tip.title == "Sbalený callout")
    #expect(tip.location.lines == 3...5)
    let expanded = note.callouts[2]
    #expect(expanded.fold == .expanded && expanded.title.isEmpty && expanded.location.lines == 7...8)
}

@Test func calloutTypesAndAliases() {
    func canonical(_ type: String) -> (String, Bool)? {
        MarkdownDocument("> [!\(type)] x").callouts.first.map { ($0.canonicalType, $0.isKnownType) }
    }
    for type in [
        "note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote", "you", "agent",
    ] {
        #expect(canonical(type)?.0 == type && canonical(type)?.1 == true, "\(type)")
    }
    let aliases: [String: String] = [
        "abstract": "info", "summary": "info", "tldr": "info", "todo": "info", "hint": "tip", "check": "success",
        "done": "success", "help": "question", "faq": "question", "caution": "warning", "attention": "warning",
        "error": "danger", "fail": "danger", "failure": "danger", "missing": "danger", "cite": "quote",
    ]
    for (alias, target) in aliases {
        #expect(canonical(alias)?.0 == target && canonical(alias)?.1 == true, "\(alias)")
    }
    // Unknown types are `note`, the type stays as written; case does not matter.
    let unknown = MarkdownDocument("> [!Neznámý] Titulek").callouts.first
    #expect(unknown?.type == "Neznámý" && unknown?.canonicalType == "note" && unknown?.isKnownType == false)
    #expect(canonical("WARNING")?.0 == "warning" && canonical("Tip")?.1 == true)
    #expect(MarkdownDocument("> [!WARNING]").callouts.first?.type == "WARNING")
}

@Test func calloutsAreOnlyCalloutsAtTheStartOfAQuote() {
    #expect(MarkdownDocument("> text\n> [!note] not a callout").callouts.isEmpty)
    #expect(MarkdownDocument("[!note] bez citace").callouts.isEmpty)
    #expect(MarkdownDocument("> [!] prázdný typ").callouts.isEmpty)
    #expect(MarkdownDocument("> [!note]x").callouts.isEmpty)
    #expect(MarkdownDocument("```\n> [!note] v kódu\n```").callouts.isEmpty)
    #expect(MarkdownDocument("%% > [!note] %%").callouts.isEmpty)
    // A callout in a list item, two callouts that touch, a callout in a quote.
    let list = MarkdownDocument("- > [!tip] A\n  > tělo\n- > [!bug] B\n  > tělo\n")
    #expect(list.callouts.map(\.type) == ["tip", "bug"])
    #expect(list.callouts.map(\.location.lines) == [0...1, 2...3])
    let nested = MarkdownDocument("> [!note] Vnější\n> > [!tip] Vnitřní\n> > tělo\n> zpět\n\nText")
    #expect(nested.callouts.map(\.type) == ["note", "tip"])
    #expect(nested.callouts[0].location.lines == 0...3)
    #expect(nested.callouts[1].location.lines == 1...3)  // "zpět" is lazy text of the inner paragraph
    let ended = MarkdownDocument("> [!note] Vnější\n> > [!tip] Vnitřní\n> > tělo\n>\n> zpět\n")
    #expect(ended.callouts.map(\.location.lines) == [0...4, 1...2])
    // Content of a callout is parsed: links, tags, tasks.
    let content = MarkdownDocument("> [!todo] Úkoly\n> - [ ] a [[B]] #t\n")
    #expect(content.links.count == 1 && content.tags.count == 1 && content.taskLines.count == 1)
}

// MARK: Comments

@Test func commentsSingleAndMultiLine() throws {
    let text = "před %% skrytý text %% po\n%% první\ndruhý [[A]]\ntřetí %% konec\nText %% a %% b %% c\n"
    let note = MarkdownDocument(text)
    // The last `%%` is never closed: plain text.
    try #require(note.comments.count == 3)
    #expect(note.comments[0].text == " skrytý text " && note.comments[0].location.range == 5..<22)
    #expect(note.comments[1].text == " první\ndruhý [[A]]\ntřetí ")
    #expect(note.comments[1].location.lines == 1...3)
    #expect(note.comments[2].text == " a ")
    #expect(note.links.isEmpty)
}

@Test func commentsNeverOpenOrCloseInCode() {
    #expect(MarkdownDocument("`%%` a [[A]] `%%`").comments.isEmpty)
    #expect(MarkdownDocument("`%%` a [[A]] `%%`").links.count == 1)
    #expect(MarkdownDocument("```\n%% a\n```\n[[A]]\n").comments.isEmpty)
    #expect(MarkdownDocument("\\%% a %%").comments.isEmpty)
    // Unclosed: plain text, nothing is hidden.
    let open = MarkdownDocument("%% neuzavřený\n[[A]] #tag\n")
    #expect(open.comments.isEmpty && open.links.count == 1 && open.tags.count == 1)
    // A comment runs over blank lines up to the next `%%`; the `%%` after it is then unclosed.
    #expect(MarkdownDocument("%% a\n\n%% b %%\n").comments.map(\.text) == [" a\n\n"])
    // Adjacent comments on consecutive lines are two comments.
    #expect(MarkdownDocument("%% a %%\n%% b %%\n").comments.count == 2)
    // A comment spanning a blank line.
    #expect(MarkdownDocument("%% a\n\nb %%\n").comments.map(\.location.lines) == [0...2])
}

// MARK: Code blocks

@Test func codeBlocksHaveLanguageAndContent() throws {
    let text = """
        ```tasks
        view: today
        ```

        ```mermaid
        flowchart LR
          A --> B
        ```

        ~~~plantuml
        @startuml
        ~~~

        ```view
        x
        ```

        ```
        bez jazyka
        ```

        ```Swift {highlight}
        let a = 1
        ```
        """
    let blocks = MarkdownDocument(text).codeBlocks
    try #require(blocks.count == 6)
    #expect(blocks.map(\.kind) == [.tasks, .mermaid, .plantuml, .view, .other, .other])
    #expect(blocks.map(\.language) == ["tasks", "mermaid", "plantuml", "view", nil, "Swift"])
    #expect(blocks[0].content == "view: today" && blocks[1].content == "flowchart LR\n  A --> B")
    #expect(blocks[4].info.isEmpty && blocks[4].content == "bez jazyka")
    #expect(blocks[5].info == "Swift {highlight}" && blocks[5].language == "Swift")
    #expect(blocks.allSatisfy { $0.isClosed })
    #expect(blocks[0].location.lines == 0...2 && blocks[0].location.range == 0..<24)
    #expect(blocks[0].contentRange == 9..<20)
}

@Test func graphvizAndMarkmapBlocksAreRecognised() {
    let text =
        "```dot\ndigraph { a -> b }\n```\n\n```Graphviz\ngraph { a }\n```\n\n```markmap\n# Map\n```\n\n```dotty\n```\n"
    let blocks = MarkdownDocument(text).codeBlocks
    #expect(blocks.map(\.kind) == [.graphviz, .graphviz, .markmap, .other])
    #expect(blocks[0].content == "digraph { a -> b }" && blocks[1].language == "Graphviz")
}

@Test func codeBlockLanguageIsCaseInsensitive() {
    #expect(MarkdownDocument("```Tasks\n```").codeBlocks.first?.kind == .tasks)
    #expect(MarkdownDocument("```MERMAID\n```").codeBlocks.first?.kind == .mermaid)
    #expect(MarkdownDocument("```tasksx\n```").codeBlocks.first?.kind == .other)
    #expect(MarkdownDocument("````plantuml\n```\n````").codeBlocks.first?.content == "```")
}

@Test func codeBlockEdgeCases() throws {
    // Empty, unclosed, closing fence that is too short, tildes in backticks.
    let empty = try #require(MarkdownDocument("```\n```").codeBlocks.first)
    #expect(empty.content.isEmpty && empty.contentRange == nil && empty.isClosed)
    let unclosed = try #require(MarkdownDocument("```tasks\nview: today\n").codeBlocks.first)
    #expect(!unclosed.isClosed && unclosed.content == "view: today" && unclosed.kind == .tasks)
    #expect(unclosed.location.range == 0..<20)
    let short = try #require(MarkdownDocument("````\na\n```\nb\n````\n").codeBlocks.first)
    #expect(short.content == "a\n```\nb" && short.isClosed)
    let tildes = try #require(MarkdownDocument("```\n~~~\n```\n").codeBlocks.first)
    #expect(tildes.content == "~~~")
    // An inline "```a```" is code, not a fence.
    #expect(MarkdownDocument("```a``` text").codeBlocks.isEmpty)
    // Blank lines inside and at the end of the note without a terminator.
    let blanks = try #require(MarkdownDocument("```\n\na\n\n```").codeBlocks.first)
    #expect(blanks.content == "\na\n")
    // Indented code is not a fenced block.
    #expect(MarkdownDocument("    ```\n    x\n    ```\n").codeBlocks.isEmpty)
}

@Test func codeBlocksInQuotesAndLists() throws {
    let quote = try #require(MarkdownDocument("> ```tasks\n> view: today\n>\n> x\n> ```\n").codeBlocks.first)
    #expect(quote.kind == .tasks && quote.content == "view: today\n\nx" && quote.isClosed)
    let list = try #require(
        MarkdownDocument("- item\n  ```mermaid\n  graph\n    indented\n  ```\n- next").codeBlocks.first)
    #expect(list.content == "graph\n  indented" && list.kind == .mermaid)
    // A fence in a quote ends with the quote.
    let ended = MarkdownDocument("> ```\n> a\nb\n```c\nd\n```\n").codeBlocks
    #expect(ended.count == 2)
    #expect(ended[0].isClosed == false && ended[0].content == "a")
    #expect(ended[1].language == "c" && ended[1].content == "d")
}

@Test func codeBlockDoesNotLeakItsContent() {
    let note = MarkdownDocument("```tasks\n- [ ] úkol #tag [[A]] ^id\n# nadpis\n%% x\n```\n")
    #expect(note.taskLines.isEmpty && note.tags.isEmpty && note.links.isEmpty && note.blockIDs.isEmpty)
    #expect(note.headings.isEmpty && note.comments.isEmpty)
}

// MARK: Tasks

@Test func taskLinesAreRanges() throws {
    let text = "- [ ] a\n  - [x] b #t\n> - [@] c\n1. [-] d\n- [y] není\n* [ ]není\n```\n- [ ] kód\n```\n%% - [ ] x %%\n"
    let note = MarkdownDocument(text)
    #expect(note.taskLines.map(\.state) == [.open, .done, .inProgress, .cancelled])
    #expect(note.taskLines.map(\.location.line) == [0, 1, 2, 3])
    #expect(note.substring(note.taskLines[1].location.range) == "  - [x] b #t")
    #expect(note.substring(note.taskLines[2].checkboxRange) == "[@]")
    #expect(note.substring(note.taskLines[2].location.range) == "> - [@] c")
    // Tags in tasks are tags.
    #expect(note.tags.map(\.name) == ["t"])
}

// MARK: Lines

@Test func lineHelpers() {
    let note = MarkdownDocument("a\r\nbb\rccc\n")
    #expect(note.lineCount == 3 && note.utf16Count == 10)
    #expect(note.lineRange(0) == 0..<3 && note.lineContentRange(0) == 0..<1)
    #expect(note.lineRange(1) == 3..<6 && note.lineContentRange(1) == 3..<5)
    #expect(note.lineRange(2) == 6..<10 && note.lineText(2) == "ccc")
    #expect(note.line(at: 0) == 0 && note.line(at: 2) == 0 && note.line(at: 3) == 1 && note.line(at: 10) == 2)
    #expect(note.line(at: -5) == 0 && note.line(at: 99) == 2)
    #expect(note.lineRange(7).isEmpty && note.lineContentRange(-1).isEmpty)
    #expect(note.substring(0..<99) == "a\r\nbb\rccc\n" && note.substring(5..<5).isEmpty)
    let empty = MarkdownDocument("")
    #expect(empty.lineCount == 0 && empty.headings.isEmpty && empty.frontmatter == nil && empty.line(at: 0) == 0)
    #expect(MarkdownDocument("x").lineCount == 1 && MarkdownDocument("\n").lineCount == 1)
    #expect(MarkdownDocument("x").location(of: 0..<1).lines == 0...0)
}
