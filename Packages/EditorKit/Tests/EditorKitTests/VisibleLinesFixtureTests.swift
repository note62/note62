import Foundation
import Testing

@testable import EditorKit

/// What the editor takes a source line to show, against the same fixtures the page is tested with
/// (`Web/test/visible-lines.test.js`): the words of every line. The page turns a click into a word of the line and the
/// editor finds that word again, so the two must agree on what a line shows.
@Suite struct VisibleLinesFixtureTests {
    struct Document: Decodable, CustomTestStringConvertible {
        var name: String
        var doc: String
        var words: [String: [String]]
        /// Where the editor knowingly differs from the page, line by line.
        var editorWords: [String: [String]]?
        var testDescription: String { name }
    }

    struct Fixtures: Decodable {
        var documents: [Document]
    }

    static let documents: [Document] = {
        // Packages/EditorKit/Tests/EditorKitTests/<this file>: five levels up is the repository
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("Web/test/fixtures/visible-lines.json")
        guard let data = try? Data(contentsOf: file),
            let fixtures = try? JSONDecoder().decode(Fixtures.self, from: data)
        else { return [] }
        return fixtures.documents
    }()

    @Test func thereAreFixtures() {
        #expect(Self.documents.count >= 25)
    }

    @Test(arguments: documents)
    func everyLineShowsTheWordsTheFixtureSays(_ document: Document) {
        let text = document.doc as NSString
        for (line, expected) in document.words {
            let start = SourceJump.lineStart(Int(line) ?? 0, in: text)
            let shown = VisibleLine(lineAt: start, in: text).words
            #expect(
                shown == (document.editorWords?[line] ?? expected),
                "line \(line) of \(document.doc.debugDescription): editor finds \(shown)")
        }
    }
}
