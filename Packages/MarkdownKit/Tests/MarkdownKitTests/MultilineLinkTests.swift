import Foundation
import Testing

@testable import MarkdownKit

/// Links whose parentheses span lines, and the references in a destination, read in time linear in the text.
@Suite struct MultilineLinkTests {
    private func targets(_ text: String) -> [String] { MarkdownDocument(text).inlineDestinations.map(\.target) }

    @Test func aDestinationOnTheNextLineIsFound() {
        #expect(targets("![photo](\nattachments/photo.png\n)") == ["attachments/photo.png"])
        #expect(targets("[t](attachments/a.pdf\n\"title\")") == ["attachments/a.pdf"])
        #expect(targets("![p](\n<attachments/a b.png>\n)") == ["attachments/a b.png"])
        #expect(targets("> ![p](\n> attachments/p.png\n> )") == ["attachments/p.png"])
    }

    @Test func aLabelThatSpansLinesIsNoObstacle() {
        #expect(targets("![multi\nline](attachments/photo.png)") == ["attachments/photo.png"])
        #expect(
            targets("[![a\nb](attachments/photo.png)](attachments/a.pdf)") == [
                "attachments/photo.png", "attachments/a.pdf",
            ])
        #expect(targets("> ![multi\nline](attachments/photo.png)") == ["attachments/photo.png"])
        // A blank line ends the paragraph: the `[` before it opens nothing here.
        #expect(targets("![a\n\nb](attachments/photo.png)").isEmpty)
        #expect(targets("> ![a\n>\n> b](attachments/photo.png)").isEmpty)
    }

    @Test func onlyARealLinkThatSpansLinesSaysSo() {
        func spanning(_ text: String) -> [String] {
            MarkdownDocument(text).inlineDestinations.filter(\.spansLines).map(\.target)
        }
        #expect(spanning("![multi\nline](a.png)") == ["a.png"])
        #expect(spanning("![p](\na.png\n)") == ["a.png"])
        #expect(spanning("[t](a.pdf\n\"title\")") == ["a.pdf"])
        #expect(spanning("[a\nb]: c.png") == ["c.png"])
        #expect(spanning("[p]:\nc.png") == ["c.png"])
        // On one line the model decides; an escaped or an unmatched bracket opens no link.
        #expect(spanning("![a](a.png)\n![b](b.png)").isEmpty)
        #expect(spanning("\\[example](pic.png)\nnext").isEmpty)
        #expect(spanning("[a] b](pic.png)\nnext").isEmpty)
        #expect(spanning("[a]: c.png\n[b]: d.png").isEmpty)
    }

    @Test func theLabelStartAndTheEndOfALinkAreReported() {
        let text = "x [a\nb](c.png \"t\") y"
        let found = MarkdownDocument(text).inlineDestinations.first
        #expect(found?.labelStart == 2)
        #expect(found.map { (text as NSString).substring(with: NSRange(location: $0.linkEnd, length: 1)) } == ")")
    }

    @Test func aDefinitionIsReadWhereverItBreaks() {
        #expect(targets("[a\nb]: attachments/photo.png") == ["attachments/photo.png"])
        #expect(targets("[p]:\n<attachments/a b.png>\n\"t\"") == ["attachments/a b.png"])
        #expect(targets("[p]: attachments/photo.png \"a\nb\"") == ["attachments/photo.png"])
        // A title that is not valid makes the line no definition; a footnote is no link.
        #expect(targets("[p]: attachments/photo.png \"a\n\nb\"").isEmpty)
        #expect(targets("[^n]: attachments/photo.png\ntext").isEmpty)
    }

    @Test func theRangeIsTheDestinationAsWritten() {
        let text = "![p](\n  <attachments/a%20b.png#x>\n)"
        let found = MarkdownDocument(text).inlineDestinations
        #expect(found.map { MarkdownDocument(text).substring($0.range) } == ["attachments/a%20b.png#x"])
        #expect(found.map(\.target) == ["attachments/a b.png"])
    }

    @Test func anImageIsToldFromALink() {
        let text = "![a](\nx.png) and [b](\ny.png) ![c\nd](z.png)"
        #expect(MarkdownDocument(text).inlineDestinations.map(\.isImage) == [true, false, true])
    }

    @Test func aBlankLineEndsTheLink() {
        #expect(targets("![p](\n\nattachments/p.png)").isEmpty)
        #expect(targets("![p](attachments/p.png\n\n\"t\")").isEmpty)
        #expect(targets("![p](attachments/p.png \"a\n\nb\")").isEmpty)
        #expect(targets("![p](<attachments/a\nb.png>)").isEmpty)
    }

    @Test func aLinkOnOneLineOrAnExternalOneIsNotListed() {
        #expect(targets("![p](attachments/p.png)").isEmpty)  // no line break: the model has every link
        #expect(targets("[t](\nhttps://example.com/a.png\n)").isEmpty)
    }

    @Test func anEvenRunOfBackslashesDoesNotEscapeTheBracket() {
        let found = MarkdownDocument("\\\\![a](\nx.png) \\![b](\ny.png)").inlineDestinations
        #expect(found.map(\.isImage) == [true, true])
        let escaped = MarkdownDocument("![a \\] b](\nx.png)").inlineDestinations
        #expect(escaped.map(\.isImage) == [true])
    }

    @Test func codeAndCommentsAreLeftOut() {
        #expect(targets("```\n![p](\na.png\n)\n```\n").isEmpty)
        #expect(targets("%%\n![p](\na.png\n)\n%%\n").isEmpty)
    }

    #if DEBUG
    /// Texts of `size` repeats that make a scan that starts again at every `](` or `]:` quadratic (each starts with
    /// a `[`, so that the label is open).
    private static let texts: [@Sendable (Int) -> String] = [
        { "[" + String(repeating: "](a\n", count: $0) }, { "[" + String(repeating: "](a\n\"t", count: $0) },
        { "[" + String(repeating: "](a (t\n", count: $0) }, { "[" + String(repeating: "](<a\n", count: $0) },
        { "[" + String(repeating: "](<a ", count: $0) + "\n>" },
        { "[" + String(repeating: "](a](a(", count: $0) + "\n)" },
        { "[" + String(repeating: "](", count: $0) + "\n" }, { "[](" + String(repeating: " ", count: $0) + "\na\n)" },
        { "[" + String(repeating: "](a \"x", count: $0) + "\n" },
        { "[" + String(repeating: "]:a \"x", count: $0) + "\n" },
        { "[" + String(repeating: "]:<a\n", count: $0) }, { "[" + String(repeating: "]: a (t\n", count: $0) },
        { String(repeating: "[a\n", count: $0) + "](x.png)" },
    ]

    @Test(arguments: MultilineLinkTests.texts.indices) func theScanStaysLinear(_ index: Int) {
        let text = Self.texts[index](20_000)
        let quarter = Self.texts[index](5_000)
        let full = ScanSteps.measure { _ = MarkdownDocument(text).inlineDestinations }
        let short = ScanSteps.measure { _ = MarkdownDocument(quarter).inlineDestinations }
        #expect(full <= 80 * text.utf16.count, "text \(index): \(full) steps for \(text.utf16.count) units")
        #expect(full <= 6 * max(short, 1000), "text \(index): \(short) steps for a quarter, \(full) for all")
    }
    #endif
}

@Suite struct CharacterReferenceScanTests {
    private func decoded(_ text: String) -> String { LinkParsing.unescape(Array(text.unicodeScalars)[...]) }

    @Test func aReferenceIsDecodedWherever() {
        #expect(decoded("a&amp;b&#x41;c&#66;d&auml;") == "a&bAcBdä")
        // Only the last `&` is a reference.
        #expect(decoded(String(repeating: "&", count: 100) + "amp;") == String(repeating: "&", count: 100))
    }

    @Test func aReferenceFartherThanTheLongestOneIsNotOne() {
        // 34 characters between `&` and `;`: no reference, the text stays as written.
        let name = String(repeating: "a", count: 40)
        #expect(decoded("&\(name);") == "&\(name);")
        // The `;` at the very edge of the window still closes a number of eight digits.
        #expect(decoded("&#00000065;") == "A")
    }

    #if DEBUG
    @Test func aRunOfAmpersandsIsNotSearchedToTheEndOnceForEach() {
        let text = String(repeating: "&", count: 80_000)
        let steps = ScanSteps.measure { _ = decoded(text) }
        #expect(steps <= 40 * text.count, "\(steps) steps for \(text.count) ampersands")
        let quarter = String(text.prefix(20_000))
        let short = ScanSteps.measure { _ = decoded(quarter) }
        #expect(steps <= 6 * short)
        // With a `;` far away, as in a long title.
        let withEnd = text + ";"
        #expect(ScanSteps.measure { _ = decoded(withEnd) } <= 40 * withEnd.count)
        #expect(decoded(withEnd) == withEnd)
    }
    #endif

    @Test(arguments: [
        ("[intro] ![](\n#photo.png)", true), ("![a] [b](\nx)", false), ("![a [b] c](\nx)", true),
        ("![a\\]](\nx)", true),
    ])
    func theBracketThatALabelClosesTellsAnImageFromALink(_ text: String, _ isImage: Bool) {
        #expect(MarkdownDocument(text).inlineDestinations.map(\.isImage) == [isImage])
    }
}
