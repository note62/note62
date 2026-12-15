import Testing

@testable import MarkdownKit

// Link references, footnotes, setext headings, display math, raw HTML and autolinks (issue #181).

private func tokenizer(_ text: String, applying edits: [(Range<Int>, String)]) -> MarkdownTokenizer {
    var tokenizer = MarkdownTokenizer(text)
    for (range, replacement) in edits { tokenizer.replace(range, with: replacement) }
    return tokenizer
}

// MARK: Reference links

@Test func referenceLinksNeedADefinition() {
    let text =
        "[foo][bar] and [baz][] and [qux] and ![img][pic]\n\n[bar]: /a\n[baz]: /b \"title\"\n[qux]: <c d>\n[pic]: i.png\n"
    #expect(texts(text, .linkReference) == ["[foo][bar]", "[baz][]", "[qux]"])
    #expect(texts(text, .imageReference) == ["![img][pic]"])
    #expect(texts(text, .linkDefinition) == ["[bar]:", "[baz]:", "[qux]:", "[pic]:"])
    #expect(texts(text, .linkTarget) == ["bar", "pic", "/a", "/b", "c d", "i.png"])
    // Without a definition nothing is a link.
    #expect(texts("[foo][bar] and [baz]\n", .linkReference).isEmpty)
    #expect(texts("[x]: /url\n", .linkReference).isEmpty)
}

@Test func referenceLabelsAreMatchedLikeCommonMark() {
    #expect(texts("[Foo  BAR]\n\n[foo bar]: /u\n", .linkReference) == ["[Foo  BAR]"])
    #expect(texts("[ẞ]\n\n[SS]: /u\n", .linkReference) == ["[ẞ]"])
    #expect(texts("[α]\n\n[Α]: /u\n", .linkReference) == ["[α]"])
    // An escaped bracket belongs to the label; a label has no brackets of its own.
    #expect(texts("[a\\]]\n\n[a\\]]: /u\n", .linkReference) == ["[a\\]]"])
    #expect(texts("[[a]]\n\n[a]: /u\n", .linkReference).isEmpty)
    #expect(texts("\\[a]\n\n[a]: /u\n", .linkReference).isEmpty)
}

@Test func definitionsAreBlocksOfTheirOwn() {
    // A definition cannot interrupt a paragraph, it can follow another definition, a heading, and sit in a quote.
    #expect(texts("text\n[a]: /u\n\n[a]\n", .linkReference).isEmpty)
    #expect(texts("[a]: /u\n[b]: /v\n\n[a][b]\n", .linkDefinition) == ["[a]:", "[b]:"])
    #expect(texts("> [a]: /u\n\n[a]\n", .linkReference) == ["[a]"])
    #expect(texts("- [a]: /u\n\n[a]\n", .linkReference) == ["[a]"])
    // Not definitions: indented code, a fence, a title followed by text, no destination.
    #expect(texts("    [a]: /u\n\n[a]\n", .linkReference).isEmpty)
    #expect(texts("```\n[a]: /u\n```\n\n[a]\n", .linkReference).isEmpty)
    #expect(texts("[a]: /u \"t\" x\n\n[a]\n", .linkReference).isEmpty)
    #expect(texts("[a]:\n\n[a]\n", .linkReference).isEmpty)
    // A definition inside a comment is plain text.
    #expect(texts("%% [a]: /u %%\n\n[a]\n", .linkReference).isEmpty)
    // After a definition a line of `=` is text; the paragraph after it can be a setext heading.
    #expect(texts("[a]: /u\n===\n", .headingMarker).isEmpty)
    #expect(texts("[a]: /u\nText\n===\n", .headingMarker) == ["==="])
}

@Test func linksDoNotContainLinks() {
    // The inner link wins, the outer brackets are text.
    let text = "[foo [bar](/u)][ref] and [foo [bar]][ref]\n\n[ref]: /r\n[bar]: /b\n"
    #expect(texts(text, .link) == ["[bar](/u)"])
    #expect(texts(text, .linkReference) == ["[ref]", "[bar]", "[ref]"])
    // An image in a link, and a link in an image description.
    #expect(texts("[![a](b.png)](/u)\n", .link) == ["[![a](b.png)](/u)"])
    #expect(texts("[![a](b.png)](/u)\n", .image) == ["![a](b.png)"])
    #expect(texts("![a [b](/u)](/i)\n", .image) == ["![a [b](/u)](/i)"])
    #expect(texts("![a [b](/u)](/i)\n", .link).isEmpty)
    // The text of an image is not formatted.
    #expect(texts("![a *b*](/i)\n", .emphasis).isEmpty)
}

@Test func referencesAreNotNote62Syntax() {
    // Wikilinks, badges, task checkboxes and callouts keep their meaning when the same word is defined.
    let text =
        "[[foo]] [foo]{.badge .green}\n- [x] done [x]\n> [!note] [x]\n\n[foo]: /u\n[x]: /v\n"
    #expect(texts(text, .wikilink) == ["[[foo]]"])
    #expect(texts(text, .badge) == ["[foo]{.badge .green}"])
    #expect(texts(text, .taskCheckbox(.done)) == ["[x]"])
    #expect(texts(text, .calloutMarker) == ["[!note]"])
    // The checkbox is no link, the `[x]` in the text and in the title of the callout are references.
    #expect(texts(text, .linkReference) == ["[x]", "[x]"])
}

@Test func referencesFollowTheDefinitionsWhileEditing() {
    // The links in the text go away and come back with the definition, wherever the edit is.
    let text = "see [foo] and [Bar][b]\n\ntext\n\n[foo]: /u\n[b]: /v\n"
    var tokenizer = MarkdownTokenizer(text)
    #expect(tokenizer.tokens.filter { $0.kind == .linkReference }.count == 2)
    let units = Array(text.utf16)
    let start = Array("[foo]: /u\n".utf16)
    let at = (0...units.count - start.count).first { Array(units[$0..<($0 + start.count)]) == start } ?? 0
    var current = text
    func check(_ expected: Int, _ message: String) {
        #expect(tokenizer.tokens == MarkdownTokenizer(current).tokens, "\(message): tokens of a fresh scan")
        #expect(tokenizer.tokens.filter { $0.kind == .linkReference }.count == expected, "\(message)")
    }
    // Delete the definition, put it back, rename its label.
    tokenizer.replace(at..<(at + start.count), with: "")
    current = String(decoding: Array(units[..<at]) + Array(units[(at + start.count)...]), as: UTF16.self)
    check(1, "deleted")
    tokenizer.replace(at..<at, with: "[foo]: /u\n")
    current = text
    check(2, "restored")
    tokenizer.replace((at + 1)..<(at + 2), with: "x")
    current = String(decoding: Array(units[...at]) + Array("x".utf16) + Array(units[(at + 2)...]), as: UTF16.self)
    check(1, "label renamed")
    tokenizer.replace(at + 1..<(at + 2), with: "f")
    current = text
    check(2, "label back")
    // A fence that swallows the definition.
    tokenizer.replace(0..<0, with: "```\n")
    current = "```\n" + text
    check(0, "fenced")
}

// MARK: Footnotes

@Test func footnotesNeedTheirNote() {
    let text = "Text[^1] and[^x] and[^missing].\n\n[^1]: The note.\n[^x]: Another [[Link]].\n"
    #expect(texts(text, .footnoteReference) == ["[^1]", "[^x]"])
    #expect(texts(text, .linkDefinition) == ["[^1]:", "[^x]:"])
    #expect(texts(text, .wikilink) == ["[[Link]]"])
    #expect(texts("A[^a]\n\n[^a]:text\n", .footnoteReference) == ["[^a]"])
    // The note's lines go on with an indented line, which is not code.
    #expect(texts("[^a]: One\n    two\n", .indentedCode).isEmpty)
    // Footnotes are not links of the model.
    #expect(MarkdownDocument(text).links.map(\.target) == ["Link"])
}

// MARK: Setext headings

@Test func setextHeadings() {
    #expect(kinds("Title\n=====\n", of: "Title\n").contains(.heading(level: 1)))
    #expect(kinds("Title\n-----\n", of: "Title\n").contains(.heading(level: 2)))
    #expect(texts("Title\n=====\ntext\n", .headingMarker) == ["====="])
    #expect(texts("Title\n-\n", .headingMarker) == ["-"])
    // After a blank line or another block `---` is a thematic break, `===` is text.
    #expect(texts("Title\n\n---\n", .thematicBreak) == ["---\n"])
    #expect(texts("> quote\n\n===\n", .headingMarker).isEmpty)
    #expect(texts("- item\n---\n", .thematicBreak) == ["---\n"])
    #expect(texts("| a | b |\n| - | - |\n| 1 | 2 |\n---\n", .thematicBreak) == ["---\n"])
    // An underline of other characters or with something after it is text.
    #expect(texts("Title\n== =\n", .headingMarker).isEmpty)
    #expect(texts("Title\n--- x\n", .headingMarker).isEmpty)
    #expect(texts("Title\n    ===\n", .headingMarker).isEmpty)
    // In quotes and list items; the underline has to be in the same container.
    #expect(texts("> Title\n> ---\n", .headingMarker) == ["---"])
    #expect(texts("- Title\n  ===\n", .headingMarker) == ["==="])
    #expect(texts("> Title\n---\n", .thematicBreak) == ["---\n"])
    // A task is a task, a heading in a list item is not the line of a task.
    #expect(texts("- [ ] Task\n  ---\n", .headingMarker).isEmpty)
    // Of a paragraph of several lines the last one is the heading (the tokenizer looks one line ahead).
    let several = MarkdownDocument("First\nSecond\n---\n")
    #expect(several.headings.map(\.text) == ["First Second"])
    // The first line `---` is the frontmatter, not an underline.
    #expect(texts("---\nTitle\n---\n", .headingMarker).isEmpty)
}

@Test func aSetextHeadingTakesTheWholeParagraph() {
    let note = MarkdownDocument("Intro\n\nfirst line\n  second #tag\nthird\n---\n\n- item a\n  item b\n  ===\n")
    #expect(note.headings.map(\.text) == ["first line second #tag third", "item a item b"])
    #expect(note.headings.map(\.location.line) == [2, 7])
    #expect(note.substring(note.headings[0].textRange) == "first line\n  second #tag\nthird")
    checkConsistency(
        "Intro\n\nfirst line\n  second\nthird\n---\n\n- item a\n  item b\n  ===\n> q1\n> q2\n> ---\n", "setext")
}

@Test func setextHeadingsInTheModel() {
    let note = MarkdownDocument("Title one\n=========\n\nText\n\nTitle two  \n---\n# Atx\n")
    #expect(note.headings.map(\.text) == ["Title one", "Title two", "Atx"])
    #expect(note.headings.map(\.level) == [1, 2, 1])
    #expect(note.headings.map(\.location.line) == [0, 5, 7])
    // A block ID is not at the end of a heading text.
    #expect(MarkdownDocument("Title ^id\n===\n").blockIDs.isEmpty)
    checkConsistency("Title one\n=========\n\nText ^id\n\nTitle two\n---\n# Atx\n> Q\n> ===\n", "setext")
}

// MARK: Display math

@Test func displayMathBlocks() {
    let note = MarkdownDocument("Text\n\n$$\na^2\n\nb\n$$\nafter #tag\n\n$$ x $$\n\n$$\nnever closed\n")
    // A block that is never closed is plain text (docs/02).
    #expect(note.mathBlocks.map(\.content) == ["$$\na^2\n\nb\n$$", "$$ x $$"])
    #expect(note.mathBlocks.map(\.isClosed) == [true, true])
    #expect(note.mathBlocks.map(\.location.lines) == [2...6, 9...9])
    #expect(note.tags.map(\.name) == ["tag"])
    // Inside the block nothing else is recognised.
    #expect(MarkdownDocument("$$\n#tag [[link]] **b**\n$$\n").tags.isEmpty)
    #expect(MarkdownDocument("$$\n[[link]]\n$$\n").links.isEmpty)
    // Two `$$` in the first line are inline math, in a quote or a list item the block ends with its container.
    #expect(MarkdownDocument("$$a$$ and $$b$$\n").mathBlocks.isEmpty)
    #expect(texts("$$a$$ and $$b$$\n", .math) == ["$$a$$", "$$b$$"])
    // In a quote or a list item a block ends with its container; without a closing `$$` it was never a block.
    let quoted = MarkdownDocument("> $$\n> a #in\n\n#tag\n")
    #expect(quoted.mathBlocks.isEmpty)
    #expect(quoted.tags.map(\.name) == ["in", "tag"])
    #expect(MarkdownDocument("> $$\n> a\n> $$\n\n#tag\n").mathBlocks.map(\.location.lines) == [0...2])
    checkConsistency("$$\na\n$$\n- $$\n  b\n  $$\n> $$\n> c\n> $$\ntext $$x$$ more\n$$ y $$\n", "math")
}

@Test func unclosedDisplayMathIsPlainText() {
    // `$$$` does not open a block, and an unclosed `$$` takes nothing from the rest of the note.
    let note = MarkdownDocument("$$$ ušetřeno #finance\n- [ ] zaplatit #byt\n[[Rozpočet]]\n")
    #expect(note.mathBlocks.isEmpty)
    #expect(note.tags.map(\.name) == ["finance", "byt"])
    #expect(note.links.count == 1)
    let open = MarkdownDocument("$$ ušetřeno #finance\n- [ ] zaplatit #byt\n[[Rozpočet]]\n")
    #expect(open.mathBlocks.isEmpty)
    #expect(open.tags.map(\.name) == ["finance", "byt"])
    #expect(open.links.count == 1)
    // A later `$$` closes the block again, so the rest is math until there.
    let closed = MarkdownDocument("$$ a\n#in\n$$\n#out\n")
    #expect(closed.mathBlocks.count == 1)
    #expect(closed.tags.map(\.name) == ["out"])
    // Typing the closing `$$` and deleting it again.
    var tokenizer = MarkdownTokenizer("$$\n#in\ntext #out\n")
    #expect(texts(tokenizer.text, .tag) == ["#in", "#out"])
    tokenizer.replace(("$$\n#in\ntext #out\n").utf16.count..<("$$\n#in\ntext #out\n").utf16.count, with: "$$\n#after\n")
    #expect(texts(tokenizer.text, .tag) == ["#after"])
    #expect(tokenizer.tokens == MarkdownTokenizer(tokenizer.text).tokens)
    checkConsistency("$$ a\n- [ ] x #t\n\n> $$ q\n> b\n\n$$$ c\n#end\n", "unclosed math")
}

// MARK: Raw HTML and autolinks

@Test func rawHTMLTagsAreNotMarkdown() {
    #expect(texts("<a href=\"*\">x* *y*</a>\n", .emphasis) == ["*y*"])
    #expect(texts("[foo <bar attr=\"](baz)\">\n", .link).isEmpty)
    #expect(texts("<span title='#tag [[x]]'> #real </span>\n", .tag) == ["#real"])
    #expect(texts("<span title='#tag [[x]]'>#real</span>\n", .wikilink).isEmpty)
    #expect(texts("a <b c> d <br/> e </i>\n", .tag).isEmpty)
    // Not tags: `<` followed by a space, a lone `<`.
    #expect(texts("1 < 2 and 3 > 2 *x*\n", .emphasis) == ["*x*"])
}

@Test func autolinks() {
    #expect(
        texts("<a+b+c:d> <https://e.com/x?y=1> <foo@bar.example.com> <m:abc> <a b:c>\n", .url) == [
            "<a+b+c:d>", "<https://e.com/x?y=1>", "<foo@bar.example.com>",
        ])
    #expect(texts("<https://foo.bar/baz bim>\n", .url) == ["https://foo.bar/baz"])
    #expect(texts("<http://a.b/%3C>\n", .url) == ["<http://a.b/%3C>"])
}

@Test func extendedAutolinks() {
    func urls(_ text: String) -> [String] { texts(text, .url) }
    #expect(
        urls("Visit www.commonmark.org/help, or www.example.org.\n") == ["www.commonmark.org/help", "www.example.org"])
    #expect(urls("a.b-c_d@a.b. and foo@bar.baz\n") == ["a.b-c_d@a.b", "foo@bar.baz"])
    #expect(urls("a.b-c_d@a.b- a.b-c_d@a.b_ hello@mail+xyz.example\n").isEmpty)
    #expect(
        urls("mailto:foo@bar.baz and xmpp:foo@bar.baz/txt/bin and a:b@c.de\n") == ["mailto:foo@bar.baz"])
    // Not in code, not in the text of a link, not in a link destination, and dates and tags are not addresses.
    #expect(urls("`a@b.cz` [a@b.cz](x) [t](mailto:a@b.cz) ![a@b.cz](i.png)\n").isEmpty)
    #expect(urls("mail@2026-12-11 and @2026-12-11 and a@b\n").isEmpty)
    #expect(texts("[x https://e.com](y)\n", .url).isEmpty)
}

@Test func linkTextMayHoldAnImage() {
    let note = MarkdownDocument("[![moon](moon.jpg)](/uri) and [![a](b.png)][ref]\n\n[ref]: /r\n")
    // The last one is the definition of `ref` (#222).
    #expect(note.links.map(\.kind) == [.markdown, .image, .image, .markdown])
    #expect(note.links.map(\.target) == ["/uri", "moon.jpg", "b.png", "/r"])
    #expect(texts(note.text, .imageReference).isEmpty)
    #expect(texts(note.text, .linkReference) == ["[![a](b.png)][ref]"])
}

// MARK: Lists

@Test func emptyListItemsStartNewItems() {
    #expect(texts("- foo\n-\n- bar\n", .listMarker).count == 3)
    #expect(texts("1. foo\n2.\n3. bar\n", .listMarker).count == 3)
    #expect(texts("* a\n*\n\n* c\n", .listMarker).count == 3)
    // An empty item still cannot interrupt a paragraph that it continues.
    #expect(texts("foo\n-\n", .listMarker).isEmpty)
    #expect(texts("> foo\n> *\n", .listMarker).isEmpty)
}

// MARK: A changed label scans only the lines that look it up

@Test func changingALabelScansOnlyTheLinesThatUseIt() {
    let filler = String(repeating: "plain text #t\n", count: 300)
    let text = filler + "\nsee [foo] and [a [b] c][r]\n\n" + filler + "\n[foo]: /u\n[r]: /u\n"
    var tokenizer = MarkdownTokenizer(text)
    let user = filler.utf16.count + 1
    // A new definition of `b`: the outer reference is not a link any more (links do not contain links).
    let end = tokenizer.utf16Count
    let before = tokenizer.scannedLines
    let update = tokenizer.replace(end..<end, with: "\n[b]: /x\n")
    #expect(update.isComplete)
    #expect(tokenizer.scannedLines - before < 12, "only the line that uses the label is scanned again")
    #expect(update.range.contains(user + 3))
    let expected = MarkdownTokenizer(tokenizer.text)
    #expect(tokenizer.tokens == expected.tokens)
    // `[b]` is a link now, so the brackets around it are not one, and `[r]` is a shortcut reference of its own.
    #expect(texts(tokenizer.text, .linkReference) == ["[foo]", "[b]", "[r]"])
    // Editing the label of a definition (`[foo]: /u` becomes `[fo2o]: /u`): `[foo]` stops being a link.
    var edited = MarkdownTokenizer(text + "\n[b]: /x\n")
    let at = (text.utf16.count - "[foo]: /u\n[r]: /u\n".utf16.count) + 3
    let beforeEdit = edited.scannedLines
    _ = edited.replace(at..<(at + 1), with: "o2", budget: 0)
    var guardCount = 0
    while edited.needsRecompute, guardCount < 10 {
        _ = edited.continueRecompute(maxLines: 1)
        guardCount += 1
    }
    #expect(edited.scannedLines - beforeEdit < 12)
    #expect(edited.tokens == MarkdownTokenizer(edited.text).tokens)
}

// MARK: Definitions and the syntax of Note62

@Test func aDefinitionLineKeepsTheSyntaxOfNote62() {
    // A task state in a list item is a task state, not the label of a definition.
    for marker in ["x", "X", " ", "@", "-"] {
        let text = "- [\(marker)]: done #tag\n"
        #expect(texts(text, .linkDefinition).isEmpty, "\(marker)")
        #expect(texts(text, .tag) == ["#tag"], "\(marker)")
    }
    // Another label in a list item and the same label in a quote or outside a list are definitions.
    #expect(texts("- [y]: /u\n", .linkDefinition) == ["[y]:"])
    #expect(texts("> [x]: /u\n", .linkDefinition) == ["[x]:"])
    #expect(texts("[x]: /u\n", .linkDefinition) == ["[x]:"])
    // A wikilink as the target of a definition is still a wikilink (a back link must not go away).
    let note = MarkdownDocument("[Zdroj]: [[Kniha]]\n")
    #expect(note.links.map(\.target) == ["Kniha"])
    #expect(texts("[Zdroj]: [[Kniha]]\n", .linkDefinition).isEmpty)
    // `#project` as the destination of a definition is a destination (CommonMark), not a tag.
    #expect(texts("[x]: #projekt\n", .tag).isEmpty)
    #expect(texts("[x]: #projekt\n", .linkDefinition) == ["[x]:"])
    checkConsistency("[Zdroj]: [[Kniha]]\n\n[x]: #projekt\n- [x]: done #t\n- [ ] a\n[y]: /u\n", "definitions")
}

// MARK: Labels as the preview reads them

@Test func footnotesAreReadAsThePreviewReadsThem() {
    // The name is case sensitive and literal (`markdown-it-footnote`): anything but a space up to the `]`.
    #expect(texts("a[^A]\n\n[^a]: n\n", .footnoteReference).isEmpty)
    #expect(texts("a[^a]\n\n[^a]: n\n", .footnoteReference) == ["[^a]"])
    #expect(texts("a[^a\\b] [^a[b]\n\n[^a\\b]: n\n[^a[b]: m\n", .footnoteReference) == ["[^a\\b]", "[^a[b]"])
    #expect(texts("a[^a b]\n\n[^a b]: n\n", .footnoteReference).isEmpty)
    // Link labels: case and white space are folded, but `é` and `e` + U+0301 are two labels.
    #expect(texts("[a  b]\n\n[A B]: /u\n", .linkReference) == ["[a  b]"])
    #expect(texts("[é]\n\n[É]: /u\n", .linkReference) == ["[é]"])
    #expect(texts("[é]\n\n[e\u{301}]: /u\n", .linkReference).isEmpty)
    #expect(texts("[e\u{301}]\n\n[é]: /u\n", .linkReference).isEmpty)
}

// MARK: Destinations and titles of long lines

/// A long line answers from an index (`LinkScanIndex`), a short one by scanning; both must say the same.
@Test func theIndexOfALongLineFindsTheSameDestinationsAndTitles() {
    var random = SplitMix64(state: 181)
    let alphabet: [Unicode.Scalar] = [
        "(", ")", "(", ")", "\\", "\"", "'", "<", ">", "[", "]", "a", "b", " ", " ", "\t", "\u{A0}",
    ]
    for _ in 0..<300 {
        let length = 300 + Int(random.next() % 200)
        let s: Scalars = (0..<length).map { _ in alphabet[Int(random.next() % UInt64(alphabet.count))] }
        let memo = LineMemo()
        #expect(memo.linkIndex(s) != nil)
        for open in s.indices where s[open] == "(" {
            let direct = linkDestination(s, open, s.count)
            let indexed = linkDestination(s, open, s.count, memo)
            #expect(direct?.target == indexed?.target && direct?.title == indexed?.title && direct?.end == indexed?.end)
            if open + 1 < s.count {
                let plain = plainDestination(s, open + 1, s.count)
                #expect(plain?.end == plainDestination(s, open + 1, s.count, memo)?.end)
            }
        }
        for open in s.indices where s[open] == "\"" || s[open] == "'" || s[open] == "(" {
            #expect(titleEnd(s, open, s.count) == titleEnd(s, open, s.count, memo))
        }
    }
}

@Test func aFootnoteNeverMeetsALinkLabel() {
    let text = "a [^A] and [^a] and [a]\n\n[^a]: note\n"
    #expect(texts(text, .linkReference).isEmpty)
    #expect(texts(text, .footnoteReference) == ["[^a]"])
    #expect(texts("a [^a]\n\n[^a]: n\n[a]: /u\n", .linkReference).isEmpty)
    #expect(texts("[^a] [a]\n\n[a]: /u\n", .footnoteReference).isEmpty)
    #expect(texts("[a] [^a]\n\n[a]: /u\n", .linkReference) == ["[a]"])
}

@Test func aDefinitionKnowsWhetherAnImageUsesIt() {
    let note = MarkdownDocument("![a][i] [b][l] ![c][m] [d][m]\n\n[i]: i.png\n[l]: l.png\n[m]: m.png\n")
    let definitions = note.links.filter {
        $0.targetRange != nil && $0.text != nil && ["i", "l", "m"].contains($0.text!)
    }
    #expect(definitions.map(\.kind) == [.image, .markdown, .markdown])
    #expect(definitions.map(\.isUsedByImage) == [true, false, true])
}

@Test(arguments: [
    "![multi\nline][pic]\n\n[pic]: #p.png\n", "![multi\nline][]\n\n[multi line]: #p.png\n",
    "![multi\nline]\n\n[multi line]: #p.png\n", "x [intro] ![multi\nline][pic]\n\n[pic]: #p.png\n",
    // The line break only in the label after the text.
    "![image][pi\nc]\n\n[pi c]: #p.png\n", "![multi\nline][pi\nc]\n\n[pi c]: #p.png\n",
    // Brackets in the text before an explicit label: the text is no label, the reference still is one.
    "![multi [nested]\nline][pic]\n\n[pic]: #p.png\n",
    // An escaped bracket in the label after the text is part of it.
    "![multi\nline][pi\\]c]\n\n[pi\\]c]: #p.png\n",
    // In a block quote the markers of the next line are not part of the label.
    "> ![image][pi\n> c]\n\n[pi c]: #p.png\n", "> ![multi\n> line]\n\n[multi line]: #p.png\n",
    "> > ![image][pi\n> > c]\n\n[pi c]: #p.png\n",
    // A block quote in a list item: the marker of the item is not a marker of the quote.
    "- > ![image][pi\n  > c]\n\n[pi c]: #p.png\n", "1. > ![image][pi\n   > c]\n\n[pi c]: #p.png\n",
    "> - > ![image][pi\n>   > c]\n\n[pi c]: #p.png\n",
])
func aReferenceWithAMultilineLabelMakesItsDefinitionAnImage(_ text: String) {
    let definition = MarkdownDocument(text).links.first { $0.targetRange != nil }
    #expect(definition?.kind == .image)
    #expect(definition?.isUsedByImage == true)
}

@Test func aMultilineLinkReferenceLeavesItsDefinitionALinkAndAMixedOneIsMarked() {
    let link = MarkdownDocument("[multi\nline][pic]\n\n[pic]: p.png\n").links.first { $0.targetRange != nil }
    #expect(link?.kind == .markdown && link?.isUsedByImage == false)
    let mixed = MarkdownDocument("![a\nb][pic] [c\nd][pic]\n\n[pic]: p.png\n").links.first { $0.targetRange != nil }
    #expect(mixed?.kind == .markdown && mixed?.isUsedByImage == true)
    let split = MarkdownDocument("[text][pi\nc]\n\n[pi c]: p.png\n").links.first { $0.targetRange != nil }
    #expect(split?.kind == .markdown && split?.isUsedByImage == false)
}

/// Nested brackets over line breaks make no label each: only a bracket pair with nothing bracketed inside is read,
/// so the number of labels decoded stays linear (no timing involved).
@Test func nestedBracketsAcrossLinesAreNotDecodedAsLabels() {
    let pairs = 8000
    let nested = String(repeating: "[\n", count: pairs) + "x" + String(repeating: "]", count: pairs)
    let uses = DocumentBuilder.multilineReferenceUses(in: Array(nested.utf16))
    #expect(uses.count == 1, "only the innermost pair is a label")
    // A label of more than 999 characters is none; one of 999 is.
    func count(label length: Int) -> Int {
        let text = "![\n" + String(repeating: "a", count: length - 1) + "][]\n"
        return DocumentBuilder.multilineReferenceUses(in: Array(text.utf16)).count
    }
    #expect(count(label: 999) == 1 && count(label: 1001) == 0)
}

/// The tokens that lie in the label of a multiline reference are found by a search, not by a pass over all of them.
@Test func claimedPositionsAreFoundInTheOrderedRanges() {
    let ranges = (0..<5000).map { ($0 * 10 + 2)..<($0 * 10 + 6) }
    for position in stride(from: 0, to: 50_000, by: 7) {
        #expect(DocumentBuilder.isClaimed(position, by: ranges) == ranges.contains { $0.contains(position) })
    }
    #expect(!DocumentBuilder.isClaimed(0, by: []))
    // Many references with the same label: each is one use and one claimed range, and all of them are read.
    let text = String(repeating: "![multi\nline][pic]\n\n", count: 3000) + "[pic]: #p.png\n"
    let uses = DocumentBuilder.multilineReferenceUses(in: Array(text.utf16))
    #expect(uses.count == 3000 && uses.allSatisfy { $0.claimed != nil })
    let definition = MarkdownDocument(text).links.first { $0.targetRange != nil }
    #expect(definition?.kind == .image)
}
