import Foundation
import Testing

@testable import MarkdownKit

/// `MarkdownTokenizer.codeBlockExtent`: the fenced block a line belongs to, with the word of its language.
@Suite struct CodeBlockExtentTests {
    private let text = "intro\n```mermaid\nflowchart TD\n\nA --> B\n```\nafter\n~~~dot\ngraph\n"

    private func substring(_ text: String, _ range: Range<Int>) -> String {
        String(decoding: Array(text.utf16)[range], as: UTF16.self)
    }

    @Test func everyLineOfABlockKnowsTheBlock() throws {
        let tokenizer = MarkdownTokenizer(text)
        let offsets = [6, 17, 30, 31, 39, 42]  // the opening fence ... the closing fence
        for offset in offsets {
            let extent = try #require(tokenizer.codeBlockExtent(containingLineAt: offset), "\(offset)")
            #expect(substring(text, extent.lines) == "```mermaid\nflowchart TD\n\nA --> B\n```\n")
            #expect(extent.language.map { substring(text, $0) } == "mermaid")
        }
    }

    @Test func linesOutsideAnyFenceHaveNone() {
        let tokenizer = MarkdownTokenizer(text)
        #expect(tokenizer.codeBlockExtent(containingLineAt: 0) == nil)
        #expect(tokenizer.codeBlockExtent(containingLineAt: 45) == nil)
    }

    @Test func aBlockThatIsNotClosedGoesToTheEnd() throws {
        let tokenizer = MarkdownTokenizer(text)
        let extent = try #require(tokenizer.codeBlockExtent(containingLineAt: 58))
        #expect(substring(text, extent.lines) == "~~~dot\ngraph\n")
        #expect(extent.language.map { substring(text, $0) } == "dot")
    }

    @Test func aBlockWithoutALanguageAndOneInsideAQuote() throws {
        let plain = MarkdownTokenizer("```\ncode\n```\n")
        #expect(try #require(plain.codeBlockExtent(containingLineAt: 4)).language == nil)
        let quoted = MarkdownTokenizer("> ```plantuml\n> a -> b\n> ```\n")
        let extent = try #require(quoted.codeBlockExtent(containingLineAt: 16))
        #expect(extent.lines == 0..<quoted.utf16Count)
        #expect(extent.language.map { substring(quoted.text, $0) } == "plantuml")
    }

    @Test func theAnswerFollowsAnEdit() throws {
        var tokenizer = MarkdownTokenizer(text)
        tokenizer.replace(9..<16, with: "plantuml")
        let extent = try #require(tokenizer.codeBlockExtent(containingLineAt: 30))
        #expect(extent.language.map { substring(tokenizer.text, $0) } == "plantuml")
        #expect(MarkdownTokenizer("").codeBlockExtent(containingLineAt: 0) == nil)
    }

    @Test func aFenceCutOffByItsQuoteDoesNotSwallowTheNextOne() throws {
        let text = "> ```mermaid\n> graph TD\n```dot\ndigraph G { a -> b }\n```\n"
        let tokenizer = MarkdownTokenizer(text)
        let quoted = try #require(tokenizer.codeBlockExtent(containingLineAt: 15))
        #expect(substring(text, quoted.lines) == "> ```mermaid\n> graph TD\n")
        #expect(quoted.language.map { substring(text, $0) } == "mermaid")
        let plain = try #require(tokenizer.codeBlockExtent(containingLineAt: 35))
        #expect(substring(text, plain.lines) == "```dot\ndigraph G { a -> b }\n```\n")
        #expect(plain.language.map { substring(text, $0) } == "dot")
    }
}
