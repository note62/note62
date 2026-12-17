import Foundation
import Testing

@testable import EditorKit

/// The scanner of code blocks (docs/03): what it recognizes per language, and what it leaves alone.
@Suite struct CodeSyntaxTests {
    struct Scanned {
        var tokens: [DiagramToken]
        var units: [UInt16]
        var state: CodeScanState
    }

    /// `kind:text` of every token of the lines of `text`, scanned as one block.
    private func described(_ text: String, _ language: CodeLanguage) -> [String] {
        let result = scanned(text, language)
        let (tokens, units) = (result.tokens, result.units)
        return tokens.map { token in
            "\(token.kind):\(String(decoding: units[token.range], as: UTF16.self))"
        }
    }

    private func scanned(_ text: String, _ language: CodeLanguage) -> Scanned {
        let units = Array(text.utf16)
        let scanner = CodeLineScanner(language: language)
        var tokens: [DiagramToken] = []
        var state = CodeScanState.none
        var start = 0
        while start < units.count {
            var end = start
            while end < units.count {
                end += 1
                if units[end - 1] == 0x0A { break }
            }
            let result = scanner.scan(units, from: start, to: end, state: state)
            tokens += result.tokens
            state = result.state
            start = end
        }
        return Scanned(tokens: tokens, units: units, state: state)
    }

    // MARK: Info string

    @Test func aliasesAreRecognizedAndOthersAreNot() {
        let javascript = ["js", "javascript", "ts", "typescript", "jsx", "tsx", "JS"]
        for word in javascript { #expect(CodeLanguage(info: word) == .javascript) }
        for word in ["py", "python"] { #expect(CodeLanguage(info: word) == .python) }
        for word in ["json", "jsonc"] { #expect(CodeLanguage(info: word) == .json) }
        for word in ["yaml", "yml"] { #expect(CodeLanguage(info: word) == .yaml) }
        for word in ["sh", "bash", "zsh", "shell"] { #expect(CodeLanguage(info: word) == .shell) }
        #expect(CodeLanguage(info: "swift") == nil)
        #expect(CodeLanguage(info: "") == nil)
        #expect(BlockLanguage(info: "py") == .code(.python))
        #expect(BlockLanguage(info: "mermaid") == .diagram(.mermaid))
        #expect(BlockLanguage(info: "text") == nil)
    }

    // MARK: JavaScript

    @Test func javascriptTokens() {
        let tokens = described("const x = 0x1F + 2.5e3; // note\nreturn \"a\\\"b\" + 'c'\n", .javascript)
        #expect(
            tokens == [
                "keyword:const", "operator:=", "number:0x1F", "operator:+", "number:2.5e3", "comment:// note",
                "keyword:return", "string:\"a\\\"b\"", "operator:+", "string:'c'",
            ])
    }

    @Test func javascriptBlockCommentAndTemplateLiteralGoOverLines() {
        let result = scanned("a /* one\ntwo */ b\n`x\n${y}\n` z\n", .javascript)
        let (tokens, units, state) = (result.tokens, result.units, result.state)
        let texts = tokens.map { String(decoding: units[$0.range], as: UTF16.self) }
        #expect(texts == ["/* one", "two */", "`x", "${y}", "`"])
        #expect(tokens.map(\.kind) == [.comment, .comment, .string, .string, .string])
        #expect(state == .none)
    }

    @Test func aNameAfterADotIsNotAKeyword() {
        #expect(described("obj.default = 1", .javascript) == ["operator:=", "number:1"])
    }

    // MARK: Python

    @Test func pythonTokens() {
        let tokens = described("def f(x): # c\n    return None if x else 'a'\n", .python)
        #expect(
            tokens == [
                "keyword:def", "comment:# c", "keyword:return", "keyword:None", "keyword:if", "keyword:else",
                "string:'a'",
            ])
    }

    @Test func aPythonTripleQuotedStringGoesOverLines() {
        let result = scanned("x = \"\"\"a\n# not a comment\nb\"\"\" + 1\n", .python)
        let (tokens, state) = (result.tokens, result.state)
        #expect(tokens.map(\.kind) == [.operator, .string, .string, .string, .operator, .number])
        #expect(state == .none)
    }

    // MARK: JSON

    @Test func jsonKeysAreKeywordsAndValuesAreStrings() {
        let tokens = described("{\"a\": \"b\", \"n\": -1.5, \"t\": true, \"z\": null}\n", .json)
        #expect(
            tokens == [
                "keyword:\"a\"", "string:\"b\"", "keyword:\"n\"", "number:-1.5", "keyword:\"t\"", "keyword:true",
                "keyword:\"z\"", "keyword:null",
            ])
    }

    @Test func jsoncComments() {
        #expect(described("// a\n{ /* b */ }\n", .json) == ["comment:// a", "comment:/* b */"])
    }

    // MARK: YAML

    @Test func yamlKeysScalarsAndComments() {
        let text = "---\nname: Note # c\nlist:\n  - a: 1\n  - \"q k\": 'x'\n  - plain\nok: true\n"
        #expect(
            described(text, .yaml) == [
                "operator:---", "keyword:name", "comment:# c", "keyword:list", "operator:-", "keyword:a",
                "number:1", "operator:-", "keyword:\"q k\"", "string:'x'", "operator:-", "keyword:ok",
                "keyword:true",
            ])
    }

    @Test func aYamlUrlIsNotAKeyAndAHashInAWordIsNotAComment() {
        #expect(described("url: http://x#y\n", .yaml) == ["keyword:url"])
    }

    // MARK: Shell

    @Test func shellVariablesStringsAndComments() {
        let text = "#!/bin/sh\nif [ -n \"$HOME/${X}\" ]; then echo $1 $? # c\nfi\n"
        #expect(
            described(text, .shell) == [
                "comment:#!/bin/sh", "keyword:if", "string:\"", "operator:$HOME", "string:/",
                "operator:${X}", "string:\"", "operator:;", "keyword:then", "keyword:echo", "operator:$1",
                "operator:$?",
                "comment:# c", "keyword:fi",
            ])
    }

    @Test func aShellStringGoesOverLinesAndSingleQuotesTakeNoEscapes() {
        let result = scanned("echo 'a\\'\necho \"b\n$c\"\n", .shell)
        let (tokens, state) = (result.tokens, result.state)
        #expect(tokens.map(\.kind) == [.keyword, .string, .keyword, .string, .operator, .string])
        #expect(state == .none)
    }

    @Test func anApostropheInAPlainYamlScalarOpensNoString() {
        let result = scanned("d: it's fine\nenabled: true\n", .yaml)
        #expect(result.state == .none)
        #expect(result.tokens.map(\.kind) == [.keyword, .keyword, .keyword])
    }

    @Test func anEscapedQuoteInAShellWordOpensNoString() {
        let result = scanned("echo \\\"hello\nif x; then y; fi\n", .shell)
        #expect(result.state == .none)
        #expect(result.tokens.map(\.kind) == [.keyword, .keyword, .operator, .keyword, .operator, .keyword])
    }

    @Test func aShellCommentAfterAControlOperatorOpensNoString() {
        let result = scanned("true &&# don't stop\necho hello\n", .shell)
        #expect(result.state == .none)
        #expect(result.tokens.map(\.kind) == [.keyword, .operator, .operator, .comment, .keyword])
    }

    @Test func manyUnclosedShellExpansionsAreLinear() {
        let line = String(repeating: "${X ", count: 40_000) + "\n"
        let time = ContinuousClock().measure { _ = scanned(line, .shell) }
        #expect(time < .seconds(5))
    }

    // MARK: Edge cases

    @Test func anUnclosedStringEndsWithItsLineExceptWhereItGoesOn() {
        for language in [CodeLanguage.javascript, .python, .json] {
            let result = scanned("x = \"abc\ny = 1\n", language)
            let (tokens, state) = (result.tokens, result.state)
            #expect(tokens.contains { $0.kind == .string })
            #expect(state == .none)
        }
        let open = scanned("x = \"abc\\\n", .python).state
        #expect(open == .string(quote: 0x22, triple: false))
    }

    @Test func anUnclosedBlockCommentAndTemplateStayOpenToTheEnd() {
        #expect(scanned("a /* never\nclosed\n", .javascript).state == .blockComment)
        #expect(scanned("`never\n", .javascript).state == .string(quote: 0x60, triple: false))
        #expect(scanned("'''never\n", .python).state == .string(quote: 0x27, triple: true))
    }

    @Test func emptyInputAndBlankLinesGiveNothing() {
        for language in CodeLanguage.allCases {
            #expect(scanned("", language).tokens.isEmpty)
            #expect(scanned("\n\n   \n", language).tokens.isEmpty)
        }
    }

    @Test func aNumberInsideAWordIsNotANumber() {
        #expect(described("a1 2fa x_3", .javascript).isEmpty)
    }

    @Test func aLongLineOfNoiseIsLinear() {
        let clock = ContinuousClock()
        let line = String(repeating: "\"a\\", count: 20_000) + "\n"
        let time = clock.measure {
            for language in CodeLanguage.allCases { _ = scanned(line, language) }
        }
        #expect(time < .seconds(5))
    }

    @Test func hundredsOfLinesAreScannedInTime() {
        var text = ""
        for index in 0..<600 { text += "const k\(index) = { \"a\": [1, 2.5, \"s\"], b: `t` }; // c /* d */\n" }
        let clock = ContinuousClock()
        let time = clock.measure {
            for language in CodeLanguage.allCases { _ = scanned(text, language) }
        }
        #expect(time < .seconds(5))
    }
}
