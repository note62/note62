import Foundation
import Testing

@testable import MarkdownKit

/// `Fixtures/Conformance/link-destinations.json` is checked against the real renderer by `Web/test/link-destinations.test.js`;
/// the target MarkdownKit reads must be the same one.
@Suite struct LinkDestinationTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        var markdown: String
        /// `nil` when the renderer shows no link (a blank line inside it).
        var path: String?
        /// Every file the renderer shows, when it is more than one (an image inside a link).
        var paths: [String]?
        var testDescription: String { markdown }
    }

    static let cases: [Case] =
        (try? JSONDecoder().decode(
            [Case].self, from: ConformanceFixtures.load("link-destinations.json"))) ?? []

    /// The path the renderer shows for a destination: a leading `/` is the root of the vault, `.` and `..` segments are
    /// resolved (the model keeps the destination as written, the index resolves it).
    static func rendererPath(_ target: String) -> String {
        var parts: [Substring] = []
        for segment in target.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." { _ = parts.popLast() } else { parts.append(segment) }
        }
        return parts.joined(separator: "/")
    }

    @Test func theTableIsThere() {
        #expect(Self.cases.count > 30)
    }

    @Test(arguments: LinkDestinationTests.cases) func theTargetIsTheOneTheRendererShows(_ example: Case) {
        let document = MarkdownDocument(example.markdown)
        // A link whose parentheses span lines is not in `links` (the tokenizer reads lines); it is listed apart.
        let targets =
            document.links.filter { !$0.target.isEmpty && !$0.isExternal }.map(\.target)
            + document.inlineDestinations.map(\.target)
        // The renderer reads a leading `/` as the root of the vault; the model keeps it (resolved by the index).
        let found = targets.map(Self.rendererPath)
        if let paths = example.paths {
            #expect(Set(found) == Set(paths), "\(example.markdown.debugDescription)")
        } else {
            #expect(found.first == example.path, "\(example.markdown.debugDescription)")
        }
    }

    @Test func aReferenceThatIsNotValidStaysAsWritten() {
        func decoded(_ text: String) -> String { LinkParsing.unescape(Array(text.unicodeScalars)[...]) }
        for text in ["a&#0;b", "a&#xD800;b", "a&#x110000;b", "a&#x;b", "a&unknown;b", "a&Amp;b", "a&amp b", "a&;b"] {
            #expect(decoded(text) == text)
        }
        #expect(decoded("a&#9;b&#x41;c&amp;d\\&e") == "a\tbAc&d&e")
    }
}
