import Foundation
import Testing

@testable import MarkdownKit

private func links(_ text: String) -> [Link] { MarkdownDocument(text).links }

private func one(_ text: String) throws -> Link {
    let found = links(text)
    try #require(found.count == 1, "\(found)")
    return found[0]
}

// MARK: Wikilinks

@Test func wikilinkForms() throws {
    let plain = try one("[[Poznámka]]")
    #expect(plain.kind == .wikilink && plain.target == "Poznámka" && plain.text == nil)
    #expect(plain.heading == nil && plain.blockID == nil && plain.page == nil && !plain.isExternal)
    #expect(plain.location.range == 0..<12 && plain.targetRange == 2..<10)

    let alias = try one("[[Poznámka|vlastní text]]")
    #expect(alias.target == "Poznámka" && alias.text == "vlastní text")
    #expect(alias.targetRange == 2..<10 && alias.textRange == 11..<23)

    let heading = try one("[[Poznámka#Nadpis]]")
    #expect(heading.target == "Poznámka" && heading.heading == "Nadpis" && heading.blockID == nil)

    let both = try one("[[Poznámka#Nadpis s mezerami|text]]")
    #expect(both.heading == "Nadpis s mezerami" && both.text == "text")

    let block = try one("[[Poznámka#^id-1]]")
    #expect(block.blockID == "id-1" && block.heading == nil)

    let path = try one("[[složka/Poznámka]]")
    #expect(path.target == "složka/Poznámka")

    let own = try one("[[#Nadpis]]")
    #expect(own.target.isEmpty && own.heading == "Nadpis")
    let ownBlock = try one("[[#^odstavec]]")
    #expect(ownBlock.target.isEmpty && ownBlock.blockID == "odstavec")

    // The rest of the heading after the first `#` is the heading (nested headings keep their `#`).
    #expect(try one("[[A#B#C]]").heading == "B#C")
}

@Test func wikilinkWhitespaceAndExtension() throws {
    let spaced = try one("[[ Název | text ]]")
    #expect(spaced.target == "Název" && spaced.text == "text")
    let around = try one("[[ Název # Nadpis | text ]]")
    #expect(around.target == "Název" && around.heading == "Nadpis")
    let ext = try one("[[Poznámka.md]]")
    #expect(ext.target == "Poznámka.md" && ext.noteReference == "Poznámka")
    #expect(try one("[[Poznámka.MD#H]]").noteReference == "Poznámka")
    // A dot in the name is not an extension; `.md` alone is a name.
    #expect(try one("[[Verze 1.2 návrhu]]").noteReference == "Verze 1.2 návrhu")
    #expect(try one("[[Verze 1.2 návrhu]]").targetKind == .note)
    #expect(try one("[[.md]]").noteReference == ".md")
    // Empty page and block fragments are not fragments.
    let empty = try one("[[A#]]")
    #expect(empty.heading == nil && empty.blockID == nil)
    #expect(try one("[[A#^]]").blockID == nil)
}

@Test func wikilinkDegenerateForms() throws {
    // `[[]]` is not a link, an alias without a target is one (it points nowhere).
    #expect(links("[[]]").isEmpty)
    let aliasOnly = try one("[[|jen text]]")
    #expect(aliasOnly.target.isEmpty && aliasOnly.text == "jen text" && aliasOnly.targetRange == nil)
    #expect(try one("[[A|]]").text == nil)
    // Unclosed or nested brackets.
    #expect(links("[[A").isEmpty && links("[[A]").isEmpty && links("[A]]").isEmpty)
    #expect(links("[[A [[B]]").map(\.target) == ["B"])
    #expect(links("[[A]] [[B]]").map(\.target) == ["A", "B"])
}

@Test func wikilinkInTableEscapesThePipe() throws {
    let found = links("| a | b |\n| - | - |\n| [[Poznámka\\|text]] | x |\n")
    try #require(found.count == 1)
    #expect(found[0].target == "Poznámka" && found[0].text == "text")
    #expect(found[0].location.line == 2)
}

@Test func wikilinksAreNotInCodeCommentsOrEscapes() {
    #expect(links("`[[A]]`").isEmpty)
    #expect(links("``[[A]]`` and [[B]]").map(\.target) == ["B"])
    #expect(links("```\n[[A]]\n```\n").isEmpty)
    #expect(links("~~~md\n[[A]] and [x](y.md)\n~~~\n").isEmpty)
    #expect(links("%% [[A]] %% [[B]]").map(\.target) == ["B"])
    #expect(links("%% a\n[[A]]\nb %%\n[[B]]").map(\.target) == ["B"])
    #expect(links("    [[A]] (indented code)").isEmpty)
    #expect(links("\\[[A]]").isEmpty)
    #expect(links("- ```\n  [[A]]\n  ```\n- [[B]]").map(\.target) == ["B"])
    // An unclosed `%%` is plain text, so what follows is a link.
    #expect(links("%% [[A]]").map(\.target) == ["A"])
    // An unclosed fence runs to the end of the note.
    #expect(links("```\n[[A]]\n").isEmpty)
    // Text after a closed fence is normal text again.
    #expect(links("```\n[[A]]\n```\n[[B]]").map(\.target) == ["B"])
}

@Test func wikilinksInQuotesListsAndHeadings() {
    #expect(links("> [[A]]\n> - [[B]]\n").map(\.target) == ["A", "B"])
    #expect(links("# Nadpis [[A]]\n").map(\.target) == ["A"])
    #expect(links("- [ ] úkol [[A]] #tag\n").map(\.target) == ["A"])
    #expect(links("> [!note] [[A]]\n> text [[B]]").map(\.target) == ["A", "B"])
}

// MARK: Embeds

@Test func embedForms() throws {
    let image = try one("![[obrázek.png]]")
    #expect(image.kind == .embed && image.isEmbed && image.target == "obrázek.png" && image.targetKind == .image)
    #expect(image.width == nil && image.height == nil && image.text == nil)

    let width = try one("![[obrázek.png|300]]")
    #expect(width.width == 300 && width.height == nil && width.text == nil)
    #expect(width.textRange == 15..<18)

    let both = try one("![[obrázek.png|300x200]]")
    #expect(both.width == 300 && both.height == 200)

    let alt = try one("![[obrázek.png|popis]]")
    #expect(alt.text == "popis" && alt.width == nil)
    let altAndSize = try one("![[obrázek.png|popis|120]]")
    #expect(altAndSize.text == "popis" && altAndSize.width == 120)
    // A number that is not the last part is a text.
    let notSize = try one("![[obrázek.png|300|popis]]")
    #expect(notSize.text == "300|popis" && notSize.width == nil)
    // Sizes need digits: `300x` and `x200` are text.
    #expect(try one("![[a.png|300x]]").width == nil)
    #expect(try one("![[a.png|x200]]").text == "x200")
    #expect(try one("![[a.png|99999999]]").width == nil)

    // In a normal link the number is the text.
    let wiki = try one("[[Poznámka|300]]")
    #expect(wiki.text == "300" && wiki.width == nil)
}

@Test func embedPageAndNotes() throws {
    let pdf = try one("![[dokument.pdf#page=3]]")
    #expect(pdf.target == "dokument.pdf" && pdf.page == 3 && pdf.heading == nil && pdf.targetKind == .pdf)
    #expect(try one("![[dokument.pdf#PAGE=12]]").page == 12)
    #expect(try one("![[dokument.pdf#page=2&zoom=50]]").page == 2)
    // Not a page: no number, zero, junk after the number.
    #expect(try one("![[dokument.pdf#page=]]").heading == "page=")
    #expect(try one("![[dokument.pdf#page=0]]").page == nil)
    #expect(try one("![[dokument.pdf#page=3x]]").page == nil)

    let note = try one("![[Poznámka#Nadpis]]")
    #expect(note.targetKind == .note && note.heading == "Nadpis")
    #expect(try one("![[Poznámka#^blok]]").blockID == "blok")

    #expect(try one("![[a.mp3]]").targetKind == .audio)
    #expect(try one("![[a.mov]]").targetKind == .video)
    #expect(try one("![[a.zip]]").targetKind == .other)
    #expect(try one("![[A.PNG]]").targetKind == .image)
}

@Test(arguments: ["a.puml", "a.plantuml", "a.mermaid", "a.mmd", "Docs/tok.MERMAID", "a.b.plantuml", "A.PlantUML"])
func diagramSourcesAreDiagrams(name: String) throws {
    let embed = try one("![[\(name)]]")
    let wikilink = try one("[[\(name)]]")
    #expect(embed.targetKind == .diagram)
    #expect(wikilink.targetKind == .diagram)
}

@Test(arguments: [
    "Verze 1.2", "Poznámka", "Poznámka.md", "a.mermaidx", "a. mermaid", "mermaid", "Návrh plantuml",
    "v1.2.3 plantuml",
])
func namesThatAreNotDiagramFilesKeepTheirKind(name: String) throws {
    let link = try one("![[\(name)]]")
    #expect(link.targetKind == .note)
}

// MARK: Markdown links

@Test func markdownLinkForms() throws {
    let plain = try one("[text](cesta/Poznámka.md)")
    #expect(plain.kind == .markdown && !plain.isEmbed && plain.target == "cesta/Poznámka.md")
    #expect(plain.text == "text" && plain.title == nil && !plain.isExternal)
    #expect(plain.targetRange == 7..<24 && plain.textRange == 1..<5)
    #expect(plain.location.range == 0..<25)

    let fragment = try one("[text](Poznámka.md#Nadpis)")
    #expect(fragment.target == "Poznámka.md" && fragment.heading == "Nadpis")
    #expect(try one("[x](A.md#^blok)").blockID == "blok")
    let ownHeading = try one("[x](#Nadpis)")
    #expect(ownHeading.target.isEmpty && ownHeading.heading == "Nadpis")

    let encoded = try one("[x](../Projects/Servis%20kola.md#V%C3%BDm%C4%9Bna-%C5%99et%C4%9Bzu)")
    #expect(encoded.target == "../Projects/Servis kola.md" && encoded.heading == "Výměna-řetězu")
    #expect(try one("[x](a%zz.md)").target == "a%zz.md")

    let image = try one("![popis](../attachments/a%20b.png)")
    #expect(image.kind == .image && image.isEmbed && image.text == "popis" && image.target == "../attachments/a b.png")
    #expect(image.targetKind == .image)
    #expect(try one("![](a.png)").text == nil)
    #expect(try one("[](a.md)").text == nil)
    #expect(links("[x]()").first?.target == "")
}

@Test func markdownLinkDestinationsAndTitles() throws {
    let titled = try one("[a](b.md \"Titulek s (závorkou)\")")
    #expect(titled.target == "b.md" && titled.title == "Titulek s (závorkou)")
    #expect(try one("[a](b.md 'jednoduché')").title == "jednoduché")
    #expect(try one("[a](b.md (v závorkách))").title == "v závorkách")
    #expect(try one("[a](b.md \"escape \\\" uvnitř\")").title == "escape \" uvnitř")
    #expect(try one("[a](b.md   \"mezery\"   )").title == "mezery")

    let angle = try one("[a](<cesta s mezerami/Poznámka (1).md> \"t\")")
    #expect(angle.target == "cesta s mezerami/Poznámka (1).md" && angle.title == "t")
    #expect(angle.targetRange == 5..<(5 + "cesta s mezerami/Poznámka (1).md".utf16.count))
    #expect(try one("[a](<>)").target == "")

    // Balanced and escaped parentheses belong to a plain destination.
    #expect(try one("[a](Note_(1).md)").target == "Note_(1).md")
    #expect(try one("[a](Note\\(1.md)").target == "Note(1.md")
    // Brackets in the label, escaped brackets and code in the label.
    let nested = try one("[a [b] c](d.md)")
    #expect(nested.text == "a [b] c" && nested.target == "d.md")
    #expect(try one("[a \\] b](d.md)").text == "a \\] b")
    #expect(try one("[`]`](d.md)").target == "d.md")
    // A wikilink inside a label is text, not a second link.
    #expect(links("[[[A]]](b.md)").map(\.kind) == [.wikilink])
    #expect(links("[x [[A]] y](b.md)").map(\.kind) == [.markdown])

    // Not links: no destination, a space in a plain destination, an unclosed parenthesis.
    #expect(links("[a] (b.md)").isEmpty && links("[a](b c.md)").isEmpty && links("[a](b.md").isEmpty)
    #expect(links("[a]\n(b.md)").isEmpty)
}

@Test func externalLinks() throws {
    let web = try one("[Příklad](https://example.com/a#b)")
    #expect(web.isExternal && web.target == "https://example.com/a#b" && web.heading == nil)
    #expect(try one("[a](mailto:jan@example.com)").isExternal)
    #expect(try one("[a](//cdn.example.com/x)").isExternal)
    #expect(try one("[a](obsidian://open?vault=x)").isExternal)
    #expect(!(try one("[a](C:/soubor.md)").isExternal))
    #expect(!(try one("[a](./a:b.md)").isExternal))
    #expect(!(try one("[a](složka/a.md)").isExternal))
    #expect(!(try one("[a](1abc:x)").isExternal))
    // Bare URLs and autolinks are not links of the vault.
    #expect(links("https://example.com/a#b and <https://example.com>").isEmpty)
}

@Test func markdownLinksAreNotInCodeOrComments() {
    #expect(links("`[a](b.md)`").isEmpty)
    #expect(links("```\n[a](b.md)\n```").isEmpty)
    #expect(links("%% [a](b.md) %%").isEmpty)
    #expect(links("\\[a](b.md)").isEmpty)
    #expect(links("[a](b.md) and ![i](c.png)").map(\.kind) == [.markdown, .image])
}

// MARK: Positions

@Test func linkPositionsAreUTF16AndLines() throws {
    // The emoji is two UTF-16 units, the decomposed é is two scalars.
    let text = "😀 e\u{301} [[A]]\nřádek ![[b.png|10]] a [t](c.md)\n"
    let found = links(text)
    try #require(found.count == 3)
    let units = Array(text.utf16)
    func piece(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }
    #expect(piece(found[0].location.range) == "[[A]]" && found[0].location.line == 0)
    #expect(found[0].location.column == 6)
    #expect(piece(found[1].location.range) == "![[b.png|10]]" && found[1].location.line == 1)
    #expect(found[1].location.column == 6)
    #expect(piece(found[2].location.range) == "[t](c.md)")
    #expect(piece(found[2].targetRange ?? 0..<0) == "c.md")
    #expect(piece(found[2].textRange ?? 0..<0) == "t")
    #expect(found[0].location.lines == 0...0)
}

@Test func linksWithDifferentLineEndings() {
    for ending in ["\n", "\r\n", "\r"] {
        let text = ["[[A]]", "x [b](c.md)", "![[d.png]]"].joined(separator: ending)
        let found = links(text)
        #expect(found.map(\.target) == ["A", "c.md", "d.png"], "\(ending.debugDescription)")
        #expect(found.map(\.location.line) == [0, 1, 2], "\(ending.debugDescription)")
    }
    // A BOM is part of the first line and counts in the offsets.
    let withBOM = links("\u{FEFF}[[A]]")
    #expect(withBOM.first?.location.range == 1..<6)
    #expect(withBOM.first?.location.column == 1)
}

@Test func noteReferenceIsNFC() {
    let decomposed = links("[[Cafe\u{301}.md]]")
    #expect(decomposed.first?.noteReference == "Caf\u{E9}")
    #expect(decomposed.first?.target == "Cafe\u{301}.md")
}

// MARK: Reference links (#222)

@Test func referenceDefinitionIsALink() throws {
    let text = "Viz [kolo][a] a [servis].\n\n[a]: Kolo.md#Nadpis \"Titul\"\n[servis]: <Servis kola.md>\n"
    let found = links(text)
    try #require(found.count == 2, "\(found)")
    let first = found[0]
    #expect(first.kind == .markdown && first.target == "Kolo.md" && first.heading == "Nadpis")
    #expect(first.text == "a" && first.title == "Titul" && !first.isExternal)
    let units = Array(text.utf16)
    func slice(_ range: Range<Int>?) -> String { range.map { String(decoding: units[$0], as: UTF16.self) } ?? "" }
    #expect(slice(first.location.range) == "[a]: Kolo.md#Nadpis \"Titul\"")
    #expect(slice(first.targetRange) == "Kolo.md#Nadpis")
    #expect(slice(first.textRange) == "a")
    #expect(found[1].target == "Servis kola.md" && slice(found[1].targetRange) == "Servis kola.md")
    // The target range is inside the span of the link: that is what a rename rewrites.
    for link in found {
        let target = try #require(link.targetRange)
        #expect(link.location.range.contains(target.lowerBound) && target.upperBound <= link.location.range.upperBound)
    }
}

@Test func referenceDefinitionKinds() throws {
    // Only images use the label: an image. A link uses it too: a link.
    let images = try one("![obr][i]\n\n[i]: obr.png\n")
    #expect(images.kind == .image)
    let both = try one("![obr][i] a [text][i]\n\n[i]: obr.png\n")
    #expect(both.kind == .markdown)
    // Not used at all: still the link of the note (the destination is there).
    let unused = try one("[x]: Poznámka.md\n")
    #expect(unused.kind == .markdown)
    let folded = try one("![a][B]\n\n[b]: o.png\n")
    #expect(folded.kind == .image)
    let shortcut = try one("![x]\n\n[x]: o.png\n")
    #expect(shortcut.kind == .image)
    // Unicode case folding, as the labels are matched.
    let unicode = try one("![a][ÉCOLE]\n\n[école]: o.png\n")
    #expect(unicode.kind == .image)
}

@Test func referenceDefinitionExternalAndEncoded() throws {
    let external = try one("[a]: https://example.com/a_b\n")
    #expect(external.isExternal && external.target == "https://example.com/a_b")
    let encoded = try one("[a]: Moje%20pozn%C3%A1mka.md\n")
    #expect(encoded.target == "Moje poznámka.md" && !encoded.isExternal)
}

@Test func referenceDefinitionOnlyFirstOfALabelAndNoFootnotes() throws {
    #expect(links("[a]: A.md\n[A]: B.md\n").map(\.target) == ["A.md"])
    #expect(links("Text[^1].\n\n[^1]: /ne-odkaz\n").isEmpty)
    // Note62 syntax that is not a definition stays what it was.
    #expect(links("[Zdroj]: [[Kniha]]\n").map(\.kind) == [.wikilink])
    #expect(links("- [x]: hotovo\n").isEmpty)
    // An undefined label is no link, a definition in a quote and in a list item is.
    #expect(links("[a][b]\n").isEmpty)
    let quoted = try one("> [a]: Poznámka.md\n")
    #expect(quoted.target == "Poznámka.md")
    let listed = try one("- [a]: Poznámka.md\n")
    #expect(listed.target == "Poznámka.md")
}

@Test func referenceDefinitionsStayInTextOrder() {
    let text = "[[A]]\n\n[r]: R.md\n\n[[B]] and [m](M.md)\n"
    #expect(links(text).map(\.target) == ["A", "R.md", "B", "M.md"])
}

@Test func referenceDefinitionAfterNonBmpText() throws {
    // The ranges count UTF-16 units: an emoji takes two.
    let text = "🚲 [a][r]\n\n> [r]: 🚲.md \"t 🚲\"\n"
    let link = try one(text)
    let units = Array(text.utf16)
    let target = try #require(link.targetRange)
    #expect(String(decoding: units[target], as: UTF16.self) == "🚲.md")
    #expect(link.title == "t 🚲" && link.target == "🚲.md")
}

@Test func referenceDefinitionIsNotALinkInCodeOrComments() {
    #expect(links("```\n[a]: A.md\n```\n").isEmpty)
    #expect(links("~~~md\n[a]: A.md\n~~~\n").isEmpty)
    #expect(links("%% [a]: A.md %%\n").isEmpty)
    #expect(links("%%\n[a]: A.md\n%%\n").isEmpty)
    #expect(links("    [a]: A.md\n").isEmpty)
}

@Test func referenceDefinitionWithCRLF() throws {
    let text = "[a]: A.md \"t\"\r\n[b]: <B c.md>\r\n"
    let found = links(text)
    try #require(found.count == 2)
    let units = Array(text.utf16)
    for link in found {
        let span = String(decoding: units[link.location.range], as: UTF16.self)
        #expect(!span.contains("\r") && !span.contains("\n"), "\(span)")
    }
    #expect(found[0].location.range == 0..<13 && found[0].title == "t")
    #expect(found[1].target == "B c.md")
}

@Test func referenceDefinitionTitleForms() throws {
    let single = try one("[a]: A.md 'single'\n")
    #expect(single.title == "single" && single.target == "A.md")
    let paren = try one("[a]: A.md (paren)\n")
    #expect(paren.title == "paren" && paren.target == "A.md")
    let double = try one("[a]: A.md \"dou\\\"ble\"\n")
    #expect(double.title == "dou\"ble")
    let none = try one("[a]: A.md\n")
    #expect(none.title == nil && none.location.range == 0..<9)
}

@Test func referenceDefinitionWithAngleDestination() throws {
    let text = "[a]: <Složka s mezerou/Poznámka.md#Nadpis> \"t\"\n"
    let link = try one(text)
    #expect(link.target == "Složka s mezerou/Poznámka.md" && link.heading == "Nadpis")
    let units = Array(text.utf16)
    let target = try #require(link.targetRange)
    #expect(String(decoding: units[target], as: UTF16.self) == "Složka s mezerou/Poznámka.md#Nadpis")
}

@Test func tokensOfALineAreOrderedWhenTheScannerFindsThemOutOfOrder() {
    // Code spans are found before the emphasis around them, a link text holds more tokens.
    let texts = [
        "**a `b` c** and *d `e`* ==f `g`==\n", "[`a` *b*](c) ![x `y`](z) ~~`q`~~\n", "- [ ] **a `b`** @2026-12-11 #t\n",
        "> **x** `y` [[z|`w`]]\n",
    ]
    for text in texts {
        let tokens = MarkdownTokenizer(text).tokens
        for (a, b) in zip(tokens, tokens.dropFirst()) {
            let ordered =
                a.range.lowerBound < b.range.lowerBound
                || (a.range.lowerBound == b.range.lowerBound && a.range.upperBound >= b.range.upperBound)
            #expect(ordered, "\(text): \(a) before \(b)")
        }
    }
}
