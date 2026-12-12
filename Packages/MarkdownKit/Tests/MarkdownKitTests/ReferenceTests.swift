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
    current = String(decoding: units[..<at] + units[(at + start.count)...], as: UTF16.self)
    check(1, "deleted")
    tokenizer.replace(at..<at, with: "[foo]: /u\n")
    current = text
    check(2, "restored")
    tokenizer.replace((at + 1)..<(at + 2), with: "x")
    current = String(decoding: units[...at] + Array("x".utf16) + units[(at + 2)...], as: UTF16.self)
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
    #expect(several.headings.map(\.text) == ["Second"])
    // The first line `---` is the frontmatter, not an underline.
    #expect(texts("---\nTitle\n---\n", .headingMarker).isEmpty)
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
    #expect(note.mathBlocks.map(\.content) == ["$$\na^2\n\nb\n$$", "$$ x $$", "$$\nnever closed"])
    #expect(note.mathBlocks.map(\.isClosed) == [true, true, false])
    #expect(note.mathBlocks.map(\.location.lines) == [2...6, 9...9, 11...12])
    #expect(note.tags.map(\.name) == ["tag"])
    // Inside the block nothing else is recognised.
    #expect(MarkdownDocument("$$\n#tag [[link]] **b**\n$$\n").tags.isEmpty)
    #expect(MarkdownDocument("$$\n[[link]]\n$$\n").links.isEmpty)
    // Two `$$` in the first line are inline math, in a quote or a list item the block ends with its container.
    #expect(MarkdownDocument("$$a$$ and $$b$$\n").mathBlocks.isEmpty)
    #expect(texts("$$a$$ and $$b$$\n", .math) == ["$$a$$", "$$b$$"])
    let quoted = MarkdownDocument("> $$\n> a\n\n#tag\n")
    #expect(quoted.mathBlocks.map(\.location.lines) == [0...1])
    #expect(quoted.tags.map(\.name) == ["tag"])
    checkConsistency("$$\na\n$$\n- $$\n  b\n  $$\n> $$\n> c\n> $$\ntext $$x$$ more\n$$ y $$\n", "math")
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
        urls("mailto:foo@bar.baz and xmpp:foo@bar.baz/txt/bin\n") == ["mailto:foo@bar.baz", "xmpp:foo@bar.baz/txt"])
    // Not in code, not in the text of a link, not in a link destination, and dates and tags are not addresses.
    #expect(urls("`a@b.cz` [a@b.cz](x) [t](mailto:a@b.cz) ![a@b.cz](i.png)\n").isEmpty)
    #expect(urls("mail@2026-12-11 and @2026-12-11 and a@b\n").isEmpty)
    #expect(texts("[x https://e.com](y)\n", .url).isEmpty)
}

@Test func linkTextMayHoldAnImage() {
    let note = MarkdownDocument("[![moon](moon.jpg)](/uri) and [![a](b.png)][ref]\n\n[ref]: /r\n")
    #expect(note.links.map(\.kind) == [.markdown, .image, .image])
    #expect(note.links.map(\.target) == ["/uri", "moon.jpg", "b.png"])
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
