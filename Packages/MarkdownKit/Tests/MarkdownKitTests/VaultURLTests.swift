import Foundation
import Testing

@testable import MarkdownKit

/// `Fixtures/Conformance/vault-urls.json`: what the renderer emits for a destination in the scheme of the preview
/// (`Web/test/vault-urls.test.js`), and the file of the vault it names.
@Suite struct VaultURLTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        var markdown: String
        var url: String?
        var served: String?
        var testDescription: String { markdown }
    }

    static let cases: [Case] =
        (try? JSONDecoder().decode([Case].self, from: ConformanceFixtures.load("vault-urls.json"))) ?? []

    @Test func theTableIsThere() {
        #expect(Self.cases.count > 25)
    }

    @Test(arguments: VaultURLTests.cases.filter { $0.url != nil }) func theUrlNamesTheFileOfTheTable(_ example: Case) {
        #expect(VaultURL.parts(of: example.url ?? "")?.path == example.served, "\(example.url ?? "")")
    }

    @Test func aDestinationIsSplitIntoItsParts() {
        let parts = VaultURL.parts(of: "NOTE62://user@Vault:80/a/./b%20c.png?x=1#top")
        #expect(parts?.prefix == "NOTE62://user@Vault:80")
        #expect(parts?.path == "a/b c.png")
        #expect(parts?.suffix == "?x=1#top")
    }

    @Test func dotSegmentsStopAtTheRoot() {
        #expect(VaultURL.parts(of: "note62://vault/../../a.png")?.path == "a.png")
        #expect(VaultURL.parts(of: "note62://vault/a/%2e%2e/b.png")?.path == "b.png")
        #expect(VaultURL.parts(of: "note62://vault/a/..") == nil)
    }

    /// The page of the preview is `note62://app/…`: `//vault/…` is read in its scheme.
    @Test func aSchemeRelativeDestinationNamesTheFileOfTheVault() {
        let parts = VaultURL.parts(of: "//Vault/attachments/a%20b.png#x")
        #expect(parts?.prefix == "//Vault")
        #expect(parts?.path == "attachments/a b.png")
        #expect(parts?.suffix == "#x")
        #expect(VaultURL.parts(of: "//app/a.png") == nil)
        #expect(VaultURL.parts(of: "/vault/a.png") == nil)
    }

    /// The browser drops a tab or a line break inside a URL and the controls and spaces around it.
    @Test func tabsAndLineBreaksAreDroppedAsTheBrowserDoes() {
        #expect(VaultURL.parts(of: "note62://vault/attachments/pho\nto.png")?.path == "attachments/photo.png")
        #expect(VaultURL.parts(of: " \u{01}note62://va\tult/a\r.png\n ")?.path == "a.png")
        #expect(VaultURL.parts(of: "note62://vault/a%0Ab.png")?.path == "a\nb.png", "an encoded one stays")
    }

    @Test func otherDestinationsAreNotFilesOfTheVault() {
        for text in [
            "note62://app/a.png", "note62://vaultx/a.png", "note62://vault.example/a.png", "https://vault/a.png",
            "note62:vault/a.png", "note62://vault", "note62://vault/", "note62://vault/a\\b.png", "a.png", "",
        ] {
            #expect(VaultURL.parts(of: text) == nil, "\(text)")
        }
    }

    @Test func aDestinationInTheSchemeOfThePreviewIsKeptWholeAcrossLines() {
        let document = MarkdownDocument("![a](\nnote62://vault/attachments/photo.png\n)")
        #expect(document.inlineDestinations.map(\.target) == ["note62://vault/attachments/photo.png"])
    }
}

@Suite struct HTMLReferenceTests {
    /// Every legacy name of HTML is read without the `;`, the longest one, but not before a letter, a digit or `=`.
    @Test func aLegacyNamedReferenceIsReadWithoutTheSemicolon() {
        #expect(VaultURL.decodingHTMLReferences("copyright&copy.png") == "copyright\u{A9}.png")
        #expect(VaultURL.decodingHTMLReferences("&eacute &AElig&frac34/&yuml") == "\u{E9} \u{C6}\u{BE}/\u{FF}")
        #expect(VaultURL.decodingHTMLReferences("a&copyb&reg=c&nbsp1") == "a&copyb&reg=c&nbsp1")
        #expect(VaultURL.decodingHTMLReferences("&notin.png&sup1.png") == "&notin.png\u{B9}.png")
        #expect(VaultURL.decodingHTMLReferences("&not.png&notit") == "\u{AC}.png&notit")
    }

    /// HTML reads a C1 control as the character of Windows-1252, and every digit of a reference.
    @Test func aNumericReferenceIsReadAsTheHTMLParserReadsIt() {
        #expect(VaultURL.decodingHTMLReferences("price&#128;.png") == "price\u{20AC}.png")
        #expect(VaultURL.decodingHTMLReferences("a&#x9F;b&#x81;c") == "a\u{0178}b\u{0081}c")
        #expect(VaultURL.decodingHTMLReferences("a&#0000000065;b") == "aAb")
        #expect(VaultURL.decodingHTMLReferences("a&#x1100000000;b") == "a\u{FFFD}b")
    }

    @Test func anAttributeValueIsDecodedAsHTMLReadsIt() {
        #expect(VaultURL.decodingHTMLReferences("a&amp;b&#38;c&#x26;d&ampe") == "a&b&c&d&ampe")
        #expect(VaultURL.decodingHTMLReferences("x&amp.y&lt/z") == "x&.y</z")
        #expect(VaultURL.decodingHTMLReferences("a&ampb&amp=c&unknown;d") == "a&ampb&amp=c&unknown;d")
        #expect(VaultURL.decodingHTMLReferences("a\\&amp;b&quot;") == "a\\&b\"")
    }
}

@Suite struct HTMLReferenceOffsetsTests {
    @Test func aDecodedUnitKnowsWhereItWasWritten() {
        let text = "a&#58;//b&colon;c&#x3a"
        let decoded = VaultURL.decodingHTMLReferences(Array(text.utf16))
        #expect(String(decoding: decoded.units, as: UTF16.self) == "a://b:c:")
        #expect(decoded.sources[0] == 0..<1)
        #expect(decoded.sources[1] == 1..<6, "the whole reference")
        #expect(decoded.sources.last == 17..<22)
    }

    @Test func numbersAreDecodedWithoutTheSemicolonAndNamesAreNot() {
        #expect(VaultURL.decodingHTMLReferences("note62&#58//vault") == "note62://vault")
        #expect(VaultURL.decodingHTMLReferences("a&colon b") == "a&colon b")
        #expect(VaultURL.decodingHTMLReferences("&#0;&#xD800;") == "\u{FFFD}\u{FFFD}")
    }
}
