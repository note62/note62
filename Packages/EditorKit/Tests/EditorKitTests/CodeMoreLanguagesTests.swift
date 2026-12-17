import Foundation
import Testing

@testable import EditorKit

/// The languages added to the scanner of code blocks after the first set (docs/03, #668 part c).
@Suite struct CodeMoreLanguagesTests {
    private func scan(_ text: String, _ language: CodeLanguage) -> (tokens: [String], state: CodeScanState) {
        let units = Array(text.utf16)
        let scanner = CodeLineScanner(language: language)
        var tokens: [String] = []
        var state = CodeScanState.none
        var start = 0
        while start < units.count {
            var end = start
            while end < units.count {
                end += 1
                if units[end - 1] == 0x0A { break }
            }
            let result = scanner.scan(units, from: start, to: end, state: state)
            tokens += result.tokens.map { "\($0.kind):\(String(decoding: units[$0.range], as: UTF16.self))" }
            state = result.state
            start = end
        }
        return (tokens, state)
    }

    private func described(_ text: String, _ language: CodeLanguage) -> [String] { scan(text, language).tokens }

    // MARK: Aliases

    @Test func aliasesAreRecognized() {
        let table: [CodeLanguage: [String]] = [
            .swift: ["swift", "Swift"], .sql: ["sql", "postgres", "PostgreSQL", "sqlite", "mysql"],
            .html: ["html", "htm", "xml", "svg"], .css: ["css", "CSS"], .go: ["go", "golang"],
            .rust: ["rust", "rs"], .java: ["java"], .kotlin: ["kotlin", "kt", "kts"],
            .clang: ["c", "h", "cpp", "c++", "cc", "hpp"],
        ]
        for (language, words) in table {
            for word in words { #expect(CodeLanguage(info: word) == language, "\(word)") }
        }
        #expect(BlockLanguage(info: "kt") == .code(.kotlin))
        #expect(CodeLanguage(info: "cobol") == nil)
    }

    // MARK: Swift

    @Test func swiftKeywordsStringsNumbersAttributes() {
        let text = "@MainActor func f() -> Int { // c\n  let s = \"a\\\"b\"; return 0x1F + 1_000 }\n"
        #expect(
            described(text, .swift) == [
                "keyword:@MainActor", "keyword:func", "operator:-", "operator:>", "comment:// c", "keyword:let",
                "operator:=", "string:\"a\\\"b\"", "keyword:return", "number:0x1F", "operator:+", "number:1_000",
            ])
    }

    @Test func swiftMultilineStringAndBlockCommentGoOverLines() {
        let result = scan("let a = \"\"\"\nx // not a comment\n\"\"\" /* c\nd */ var\n", .swift)
        #expect(
            result.tokens == [
                "keyword:let", "operator:=", "string:\"\"\"", "string:x // not a comment",
                "string:\"\"\"", "comment:/* c", "comment:d */", "keyword:var",
            ])
        #expect(result.state == .none)
        #expect(described(".default", .swift).isEmpty)
    }

    // MARK: SQL

    @Test func sqlKeywordsAreCaseInsensitive() {
        let text = "SELECT a, Count(*) FROM t -- c\nWHERE x = 'it''s' AND y > 10; /* b */\n"
        #expect(
            described(text, .sql) == [
                "keyword:SELECT", "keyword:Count", "operator:*", "keyword:FROM", "comment:-- c", "keyword:WHERE",
                "operator:=", "string:'it'", "string:'s'", "keyword:AND", "operator:>", "number:10",
                "comment:/* b */",
            ])
    }

    @Test func sqlStringAndCommentGoOverLines() {
        let result = scan("select 'a\nb -- no' /* x\ny */ from\n", .sql)
        #expect(
            result.tokens == [
                "keyword:select", "string:'a", "string:b -- no'", "comment:/* x", "comment:y */", "keyword:from",
            ])
        #expect(scan("select 'open", .sql).state == .string(quote: 0x27, triple: false))
    }

    // MARK: HTML

    @Test func htmlTagsAttributesStringsAndComments() {
        let text = "<!DOCTYPE html>\n<a href=\"x\" data-id='1'>Don't <b>go</b></a><!-- c -->\n"
        #expect(
            described(text, .html) == [
                "keyword:DOCTYPE", "keyword:a", "operator:href", "string:\"x\"", "operator:data-id", "string:'1'",
                "keyword:b", "keyword:b", "keyword:a", "comment:<!-- c -->",
            ])
    }

    @Test func htmlCommentGoesOverLines() {
        let result = scan("<p>\n<!-- one\n<b> two\n--> <i>\n", .html)
        #expect(
            result.tokens == ["keyword:p", "comment:<!-- one", "comment:<b> two", "comment:-->", "keyword:i"])
        #expect(result.state == .none)
        #expect(scan("<!-- open", .html).state == .markupComment)
    }

    // MARK: CSS

    @Test func cssPropertiesNumbersAtRulesAndColors() {
        let text = "@media (min-width: 600px) {\n  a:hover { color: #fff !important; margin: -1.5em 50% }\n}\n/* c */\n"
        #expect(
            described(text, .css) == [
                "keyword:@media", "keyword:min-width", "number:600px", "keyword:color", "keyword:#fff",
                "keyword:important", "keyword:margin", "number:-1.5em", "number:50%", "comment:/* c */",
            ])
    }

    @Test func cssStringsAndCommentsGoOverLines() {
        let result = scan("a::after { content: \"x\\\"y\"; } /* a\nb */ b { }\n", .css)
        #expect(result.tokens == ["keyword:content", "string:\"x\\\"y\"", "comment:/* a", "comment:b */"])
        #expect(result.state == .none)
    }

    // MARK: Go

    @Test func goRawStringGoesOverLinesWithoutEscapes() {
        let result = scan("var s = `a\\\nb` + \"c\" // x\nfunc\n", .go)
        #expect(
            result.tokens == [
                "keyword:var", "operator:=", "string:`a\\", "string:b`", "operator:+", "string:\"c\"",
                "comment:// x", "keyword:func",
            ])
        #expect(result.state == .none)
    }

    // MARK: Rust

    @Test func rustLifetimesAreNotCharacterLiterals() {
        let text = "fn f<'a>(x: &'a str) -> char { 'x' } // c\nlet n = 5u32; '\\n'\n"
        #expect(
            described(text, .rust) == [
                "keyword:fn", "operator:<", "operator:>", "operator:&", "operator:-", "operator:>",
                "string:'x'", "comment:// c", "keyword:let", "operator:=", "number:5u32", "string:'\\n'",
            ])
    }

    // MARK: Java and Kotlin

    @Test func javaAnnotationsTextBlocksAndNumbers() {
        let result = scan("@Override public void f() { long n = 10L; String s = \"\"\"\nx\n\"\"\"; }\n", .java)
        #expect(
            result.tokens == [
                "keyword:@Override", "keyword:public", "keyword:void", "keyword:long", "operator:=", "number:10L",
                "operator:=", "string:\"\"\"", "string:x", "string:\"\"\"",
            ])
        #expect(result.state == .none)
    }

    @Test func kotlinKeywordsAndStrings() {
        let text = "fun f() = when (x) { 1 -> \"a\" /* c */ else -> null }\n"
        #expect(
            described(text, .kotlin) == [
                "keyword:fun", "operator:=", "keyword:when", "number:1", "operator:-", "operator:>", "string:\"a\"",
                "comment:/* c */", "keyword:else", "operator:-", "operator:>", "keyword:null",
            ])
    }

    // MARK: C and C++

    @Test func cDirectivesCharactersAndSuffixes() {
        let text = "#include <stdio.h>\nint main() { char c = '\\''; float f = 1.5f; return 0x10u; } // c\n"
        #expect(
            described(text, .clang) == [
                "keyword:#include", "operator:<", "operator:>", "keyword:int", "keyword:char", "operator:=",
                "string:'\\''", "keyword:float", "operator:=", "number:1.5f", "keyword:return", "number:0x10u",
                "comment:// c",
            ])
    }

    @Test func anUnclosedStringEndsWithItsLineAndAnEmptyBlockIsEmpty() {
        for language in CodeLanguage.allCases {
            #expect(scan("", language).tokens.isEmpty)
        }
        let result = scan("x = \"open\ny\n", .kotlin)
        #expect(result.tokens == ["operator:=", "string:\"open"])
        #expect(result.state == .none)
    }

    @Test func aKotlinRawStringTakesNoEscapesAndAPercentIsNotPartOfANumber() {
        let raw = scan("val p = \"\"\"C:\\\"\"\" + 1\n", .kotlin)
        #expect(raw.tokens == ["keyword:val", "operator:=", "string:\"\"\"C:\\\"\"\"", "operator:+", "number:1"])
        #expect(raw.state == .none)
        #expect(described("return 5%count;", .clang) == ["keyword:return", "number:5", "operator:%"])
    }

    @Test func aQuoteInHtmlTextOpensNothingAndATagGoesOverLines() {
        #expect(
            described("<p>Use x=\" to begin</p>\n<b>ok</b>\n", .html) == [
                "keyword:p", "keyword:p", "keyword:b", "keyword:b",
            ])
        let result = scan("<a\n  href=\"x\"\n  id='y'>t</a>\n", .html)
        #expect(
            result.tokens == ["keyword:a", "operator:href", "string:\"x\"", "operator:id", "string:'y'", "keyword:a"])
        #expect(result.state == .none)
        #expect(scan("<a href", .html).state == .markupTag)
    }

    @Test func aRustStringGoesOverLinesAndACppNumberTakesDigitSeparators() {
        let rust = scan("let s = \"first\nsecond\"; let t = 1\n", .rust)
        #expect(
            rust.tokens == [
                "keyword:let", "operator:=", "string:\"first", "string:second\"", "keyword:let", "operator:=",
                "number:1",
            ])
        #expect(
            described("int n = 1'000 + 0xFF'FFu; // size", .clang) == [
                "keyword:int", "operator:=", "number:1'000", "operator:+", "number:0xFF'FFu", "comment:// size",
            ])
    }

    @Test func anHtmlAttributeValueMayStartOnTheNextLine() {
        let result = scan("<div title=\n\n\"first <b>second\">text</div>\n", .html)
        #expect(
            result.tokens == [
                "keyword:div", "operator:title", "string:\"first <b>second\"", "keyword:div",
            ])
        #expect(result.state == .none)
        #expect(scan("<a href=\n", .html).state == .markupTagValue)
        #expect(scan("<a href=\n\n", .html).state == .markupTagValue)
        #expect(scan("<a href=\nb", .html).state == .markupTag)
    }

    @Test func anHtmlAttributeValueGoesOverLines() {
        let result = scan("<div title=\"first\n<b>second\">text</div>\n", .html)
        #expect(
            result.tokens == [
                "keyword:div", "operator:title", "string:\"first", "string:<b>second\"", "keyword:div",
            ])
        #expect(result.state == .none)
    }
}
