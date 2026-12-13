import Foundation
import Testing

@testable import MarkdownKit

// Link reference definitions over up to three lines (issue #282): `[label]:`, the destination, the title.

private func link(_ text: String) -> Link? { MarkdownDocument(text).links.first }

private func piece(_ text: String, _ range: Range<Int>?) -> String? {
    range.map { String(decoding: Array(text.utf16)[$0], as: UTF16.self) }
}

@Test func theDestinationMayBeOnTheLineAfterTheLabel() {
    let text = "[foo]:\n/url\n\n[foo]\n"
    #expect(texts(text, .linkDefinition) == ["[foo]:"])
    #expect(texts(text, .linkTarget) == ["/url"])
    #expect(texts(text, .linkReference) == ["[foo]"])
    let found = link(text)
    #expect(found?.target == "/url")
    #expect(piece(text, found?.targetRange) == "/url")
    #expect(found?.text == "foo")
    #expect(found?.location.lines == 0...1)
    #expect(piece(text, found?.location.range) == "[foo]:\n/url")
}

@Test func theTitleMayBeOnTheThirdLine() {
    let text = "   [foo]: \n      /url  \n           'the title'  \n\n[foo]\n"
    let found = link(text)
    #expect(found?.target == "/url")
    #expect(found?.title == "the title")
    #expect(found?.location.lines == 0...2)
    #expect(piece(text, found?.location.range) == "[foo]: \n      /url  \n           'the title'")
    #expect(texts(text, .linkReference) == ["[foo]"])
    let angle = link("[Foo bar]:\n<my url>\n'title'\n\n[Foo bar]\n")
    #expect(angle?.target == "my url")
    #expect(angle?.title == "title")
}

@Test func theTitleMayFollowACompleteDefinition() {
    let text = "[foo]: /foo-url \"foo\"\n[bar]: /bar-url\n  \"bar\"\n[baz]: /baz-url\n\n[foo], [bar], [baz]\n"
    let links = MarkdownDocument(text).links
    #expect(links.map(\.target) == ["/foo-url", "/bar-url", "/baz-url"])
    #expect(links.map(\.title) == ["foo", "bar", nil])
    #expect(links[1].location.lines == 1...2)
    #expect(texts(text, .linkReference) == ["[foo]", "[bar]", "[baz]"])
}

@Test func linesThatAreNoPartOfADefinitionStayText() {
    // Nothing on the next line, a blank line, a title that has junk after it, a block of its own, a `%%`.
    for text in [
        "[foo]:\n\n[foo]\n", "[foo]:\n/url \"t\" x\n\n[foo]\n", "[foo]:\n# h\n\n[foo]\n", "[foo]:\n> /url\n\n[foo]\n",
        "[foo]:\n- /url\n\n[foo]\n", "[foo]:\n===\n\n[foo]\n", "[foo]:\n/url %% c\n\n[foo]\n",
        "[foo]:\n[[Note]]\n\n[foo]\n",
        "[foo]:\n\n/url\n\n[foo]\n", "[foo]: /url\n\"t\" x\n\n[foo]\n", "[foo]: /url\n\n\"t\"\n\n[foo]\n",
        "text\n[foo]:\n/url\n\n[foo]\n", "> [foo]:\n/url\n\n[foo]\n", "[x]: /u\n[foo]:\n```\n",
    ] {
        let kinds = MarkdownTokenizer(text).lineInfos.map(\.kind)
        #expect(!kinds.contains { "\($0)" == "definitionPart" }, "\(text.debugDescription)")
    }
    // The line after a complete definition that is no title is a paragraph, and so is a later title.
    let text = "[foo]: /url\n\"t\" x\n"
    #expect(MarkdownTokenizer(text).lineInfos.map { "\($0.kind)" } == ["definition", "text"])
    #expect(link("[foo]:\n\n[foo]\n") == nil)
}

@Test func definitionsOverLinesInContainers() {
    let quote = "> [foo]:\n> /url\n> 'title'\n\n[foo]\n"
    #expect(link(quote)?.target == "/url")
    #expect(link(quote)?.title == "title")
    #expect(piece(quote, link(quote)?.targetRange) == "/url")
    let item = "- [foo]:\n  /url\n  (t)\n\n[foo]\n"
    #expect(link(item)?.target == "/url")
    #expect(link(item)?.title == "t")
    // The destination must continue the containers of the label.
    #expect(link("> [foo]:\n/url\n\n[foo]\n") == nil)
    // Indentation of four or more columns is no code here: the line goes on with the paragraph.
    #expect(link("[foo]:\n        /url\n        \"t\"\n")?.title == "t")
}

@Test func theLabelOfADefinitionOverLinesIsDefined() {
    let text = "[a][foo] and [foo] and [Foo][]\n\n[FOO]:\n  /url\n"
    #expect(texts(text, .linkReference) == ["[a][foo]", "[foo]", "[Foo][]"])
    #expect(MarkdownTokenizer(text).definedLinkLabels == ["foo"])
    // Note62 syntax is kept: a wikilink destination and a task state in a list item.
    #expect(MarkdownTokenizer("[Zdroj]:\n[[Kniha]]\n").definedLinkLabels.isEmpty)
    #expect(MarkdownTokenizer("- [x]:\n  /url\n").definedLinkLabels.isEmpty)
}

@Test func editingTheSecondLineChangesTheFirst() {
    // The line after `[foo]:` decides whether the label is defined, in both directions, and the lines that
    // look the label up follow.
    var tokenizer = MarkdownTokenizer("[foo] text\n\n[foo]:\nplain words here\n")
    #expect(texts(tokenizer.text, .linkReference).isEmpty)
    var text = tokenizer.text
    func edit(_ find: String, _ with: String) {
        let range = (text as NSString).range(of: find)
        tokenizer.replace(range.location..<(range.location + range.length), with: with)
        text = (text as NSString).replacingCharacters(in: range, with: with)
        #expect(tokenizer.tokens == MarkdownTokenizer(text).tokens, "\(text.debugDescription)")
    }
    edit("plain words here", "/url")
    #expect(texts(tokenizer.text, .linkReference) == ["[foo]"])
    edit("/url", "/url \"t\"")
    edit("/url \"t\"", "/url x y")
    #expect(texts(tokenizer.text, .linkReference).isEmpty)
    edit("/url x y", "/url")
    edit("\n", "\n\n")
    edit("/url", "/url\n\"title\"")
    edit("\"title\"", "title")
    #expect(texts(tokenizer.text, .linkReference) == ["[foo]"])
    edit("[foo]:", "[foo]: /x")
    edit("[foo]: /x", "[foo]:")
}

@Test func aFarEditOfTheTitleLineStaysLocal() {
    var text = "[a]:\n/u\n't'\n"
    for i in 0..<300 { text += "Line \(i) with #tag\n" }
    var tokenizer = MarkdownTokenizer(text)
    let before = tokenizer.scannedLines
    tokenizer.replace(9..<10, with: "x")
    #expect(tokenizer.scannedLines - before < 6)
    #expect(tokenizer.tokens == MarkdownTokenizer(tokenizer.text).tokens)
}

@Test func randomEditsOfDefinitionLinesGiveTheTokensOfAFullPass() {
    let lines = [
        "[foo]:", "[Foo]: /u", "[b]: /u \"t\"", "  /url", "/url 'x'", "<my url>", "\"title\"", "  (t)", "'t' x", "",
        "[foo] and [b][]", "text", "> [foo]:", "> /url", "> 'q'", "- [foo]:", "  /url", "- item", "# h", "===", "%% c",
        "[[Note]]", "    \"code?\"", "```", "[^1]: n", "2. [ ] x",
    ]
    var rng = SplitMix64(state: 282)
    for document in 0..<150 {
        var text = (0..<Int.random(in: 1...12, using: &rng)).map { _ in lines.randomElement(using: &rng) ?? "" }
            .joined(separator: "\n")
        var tokenizer = MarkdownTokenizer(text)
        for step in 0..<25 {
            let units = Array(text.utf16)
            let start = Int.random(in: 0...units.count, using: &rng)
            let end = min(units.count, start + Int.random(in: 0...12, using: &rng))
            let replacement = Bool.random(using: &rng) ? "" : (lines.randomElement(using: &rng) ?? "") + "\n"
            tokenizer.replace(start..<end, with: replacement, budget: Bool.random(using: &rng) ? nil : 2)
            while tokenizer.needsRecompute { tokenizer.continueRecompute(maxLines: 3) }
            text = String(decoding: units[..<start] + Array(replacement.utf16) + units[end...], as: UTF16.self)
            #expect(tokenizer.tokens == MarkdownTokenizer(text).tokens, "document \(document) step \(step)")
        }
    }
}

@Test func aTableBeforeTheLabelDoesNotHideTheDestination() {
    // `- [foo]:` ends the table, so the destination is a line of the paragraph and not a row of the table.
    for text in [
        "| a | b |\n| - | - |\n- [foo]:\n  /url\n\n[foo]\n",
        "| a | b |\n| - | - |\n> [foo]:\n> /url\n\n[foo]\n",
    ] {
        #expect(texts(text, .linkReference) == ["[foo]"], "\(text.debugDescription)")
        #expect(link(text)?.target == "/url", "\(text.debugDescription)")
    }
}
