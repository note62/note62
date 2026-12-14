import Foundation
import Testing

@testable import MarkdownKit

/// The PlantUML blocks of a note that the host answers the `!include` lines of must be the blocks the preview draws.
/// `Fixtures/Conformance/plantuml-blocks.json` is read by this test and by `Web/test/plantuml-blocks.test.js`
/// (markdown-it, the renderer of the preview): quotes that end with an unclosed fence, list items, nested quotes, fences
/// of different length and kind, indented code, HTML blocks and info strings.
struct PlantUMLBlocksTests {
    private struct Case: Decodable {
        var name: String
        var markdown: String
        var blocks: [String]
        /// What MarkdownKit finds when that differs (see `markdownKitNote`): only ever more blocks than the page draws.
        var markdownKit: [String]?
    }

    private static func cases() throws -> [Case] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Conformance/plantuml-blocks.json")
        return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
    }

    private static func unindented(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.drop { $0 == " " || $0 == "\t" } }.joined(separator: "\n")
    }

    @Test func theBlocksAreTheOnesOfTheSharedTable() throws {
        let table = try Self.cases()
        #expect(table.count > 20)
        for entry in table {
            let found = MarkdownDocument(entry.markdown).codeBlocks.filter { $0.kind == .plantuml }.map(\.content)
            // markdown-it takes the indentation of the opening fence off the lines, MarkdownKit keeps it: only the
            // text of the lines counts for the host (it looks them up trimmed)
            let expected = (entry.markdownKit ?? entry.blocks).map(Self.unindented)
            #expect(found.map(Self.unindented) == expected, Comment(rawValue: entry.name))
        }
    }
}
