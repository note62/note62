import Foundation
import Testing

@testable import EditorKit

/// The tokens of a whole file of code (JSON, YAML; #832), kept up to date with edits.
@Suite struct CodeSyntaxModelTests {
    private func described(_ model: CodeSyntaxModel, _ text: String) -> [String] {
        let units = Array(text.utf16)
        return model.allTokens.map { "\($0.kind):\(String(decoding: units[$0.range], as: UTF16.self))" }
    }

    @Test func jsonKeysStringsNumbersAndKeywords() {
        let text = "{\n  \"name\": \"note\",\n  \"n\": 12,\n  \"ok\": true\n}\n"
        let described = described(CodeSyntaxModel(text, language: .json), text)
        #expect(described.contains("keyword:\"name\""))
        #expect(described.contains("string:\"note\""))
        #expect(described.contains("number:12"))
    }

    @Test func yamlCommentsAndKeys() {
        let text = "# top\nname: note\nitems:\n  - a\n"
        let described = described(CodeSyntaxModel(text, language: .yaml), text)
        #expect(described.contains { $0.hasPrefix("comment:# top") })
        #expect(described.contains("keyword:name"))
    }

    @Test func htmlIsScannedAsMarkup() {
        let text = "<!-- c -->\n<p class=\"x\">1</p>\n"
        let described = described(CodeSyntaxModel(text, language: .html), text)
        #expect(described.contains { $0.hasPrefix("comment:<!--") })
        #expect(CodeFileLanguage(info: "html") == .html)
        #expect(CodeFileLanguage(info: "HTM") == .html)
    }

    @Test func xmlTagsAttributesAndComments() {
        let text = "<!-- c -->\n<a href=\"x\">1</a>\n"
        let described = described(CodeSyntaxModel(text, language: .xml), text)
        #expect(described.contains { $0.hasPrefix("comment:<!--") })
        #expect(described.contains { $0.hasPrefix("string:") })
        #expect(CodeFileLanguage(info: "xml") == .xml)
    }

    @Test func tokensOfARangeAreOnlyThoseThatTouchIt() {
        let text = "a: 1\nb: 2\nc: 3\n"
        let model = CodeSyntaxModel(text, language: .yaml)
        let lines = model.tokens(in: 5..<10)
        #expect(!lines.isEmpty)
        #expect(lines.allSatisfy { $0.range.lowerBound < 10 && $0.range.upperBound > 5 })
        #expect(model.tokens(in: 3..<3).isEmpty)
    }

    /// After any edit the tokens are the ones of a model built from the new text.
    @Test func anEditGivesTheSameTokensAsAFreshScan() {
        struct Edit {
            var text: String
            var range: Range<Int>
            var replacement: String
        }
        let edits = [
            Edit(text: "{\"a\": 1,\n \"b\": \"x\"}\n", range: 9..<9, replacement: "\"c\": [1, 2],\n "),
            Edit(text: "{\"a\": 1,\n \"b\": \"x\"}\n", range: 6..<7, replacement: "\"unclosed"),
            Edit(text: "a: 1\nb: \"two\nlines\"\nc: 3\n", range: 8..<9, replacement: ""),
            Edit(text: "a: 1\nb: 2\n", range: 10..<10, replacement: "c: 3\n"),
            Edit(text: "", range: 0..<0, replacement: "{}\n"),
            Edit(text: "{}", range: 2..<2, replacement: "\n\n"),
            Edit(text: "a: 1\nb: 2\nc: 3\n", range: 0..<15, replacement: "x"),
        ]
        for edit in edits {
            let (text, range, replacement) = (edit.text, edit.range, edit.replacement)
            var model = CodeSyntaxModel(text, language: text.hasPrefix("{") || text.isEmpty ? .json : .yaml)
            let language: CodeFileLanguage = text.hasPrefix("{") || text.isEmpty ? .json : .yaml
            let units = Array(text.utf16)
            let new =
                String(decoding: Array(units[..<range.lowerBound]), as: UTF16.self) + replacement
                + String(decoding: Array(units[range.upperBound...]), as: UTF16.self)
            let dirty = model.replace(range, with: replacement)
            #expect(model.allTokens == CodeSyntaxModel(new, language: language).allTokens, "\(text) → \(new)")
            #expect(dirty.lowerBound <= range.lowerBound, "\(text)")
            #expect(dirty.upperBound <= new.utf16.count)
        }
    }

    @Test func aStringThatOpensOnALaterLineIsStyledAgainDownToWhereItCloses() {
        var model = CodeSyntaxModel("a: 1\nb: 2\nc: 3\n", language: .yaml)
        let dirty = model.replace(3..<4, with: "\"x")
        #expect(dirty.upperBound > 5)
    }
}
