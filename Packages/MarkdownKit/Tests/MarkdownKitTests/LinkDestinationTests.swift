import Foundation
import Testing

@testable import MarkdownKit

/// `Fixtures/Conformance/link-destinations.json` is checked against the real renderer by `Web/test/link-destinations.test.js`;
/// the target MarkdownKit reads must be the same one.
@Suite struct LinkDestinationTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        var markdown: String
        var path: String
        var testDescription: String { markdown }
    }

    static let cases: [Case] =
        (try? JSONDecoder().decode(
            [Case].self, from: ConformanceFixtures.load("link-destinations.json"))) ?? []

    @Test func theTableIsThere() {
        #expect(Self.cases.count > 30)
    }

    @Test(arguments: LinkDestinationTests.cases) func theTargetIsTheOneTheRendererShows(_ example: Case) {
        let links = MarkdownDocument(example.markdown).links.filter { !$0.target.isEmpty && !$0.isExternal }
        // The renderer reads a leading `/` as the root of the vault; the model keeps it (resolved by the index).
        #expect(
            links.first.map { String($0.target.drop(while: { $0 == "/" })) } == example.path,
            "\(example.markdown.debugDescription)")
    }

    @Test func aReferenceThatIsNotValidStaysAsWritten() {
        func decoded(_ text: String) -> String { LinkParsing.unescape(Array(text.unicodeScalars)[...]) }
        for text in ["a&#0;b", "a&#xD800;b", "a&#x110000;b", "a&#x;b", "a&unknown;b", "a&Amp;b", "a&amp b", "a&;b"] {
            #expect(decoded(text) == text)
        }
        #expect(decoded("a&#9;b&#x41;c&amp;d\\&e") == "a\tbAc&d&e")
    }
}
