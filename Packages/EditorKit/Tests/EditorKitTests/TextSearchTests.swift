import Foundation
import Testing

@testable import EditorKit

@Suite struct TextSearchTests {
    private func found(_ query: String, in text: String, _ options: SearchOptions = SearchOptions()) -> [NSRange] {
        guard case .matches(let ranges) = TextSearch.search(query, in: text, options: options) else { return [] }
        return ranges
    }

    @Test func plainQueryIsLiteralAndIgnoresCaseByDefault() {
        #expect(found("a.c", in: "a.c abc A.C") == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
    }

    @Test func caseSensitiveOptionMatters() {
        let options = SearchOptions(caseSensitive: true)
        #expect(found("Note", in: "note Note NOTE", options) == [NSRange(location: 5, length: 4)])
    }

    @Test func wholeWordNeedsNoLetterNextToTheMatch() {
        let options = SearchOptions(wholeWord: true)
        #expect(
            found("cat", in: "cat concat cat_x cats cat.", options) == [
                NSRange(location: 0, length: 3), NSRange(location: 22, length: 3),
            ])
    }

    @Test func wholeWordWorksForAQueryThatStartsWithASymbol() {
        let options = SearchOptions(wholeWord: true)
        #expect(
            found("#tag", in: "#tag x#tag #tag", options) == [
                NSRange(location: 0, length: 4), NSRange(location: 11, length: 4),
            ])
    }

    @Test func wholeWordKnowsAccentedLetters() {
        let options = SearchOptions(wholeWord: true)
        #expect(found("ples", in: "ples koples", options) == [NSRange(location: 0, length: 4)])
        #expect(found("ž", in: "žž ž", options) == [NSRange(location: 3, length: 1)])
    }

    @Test func regexMatchesAtEveryLine() {
        let options = SearchOptions(regex: true)
        #expect(
            found("^- \\w+$", in: "- one\ntwo\n- three", options) == [
                NSRange(location: 0, length: 5), NSRange(location: 10, length: 7),
            ])
    }

    @Test func invalidRegexIsReportedAndFindsNothing() {
        #expect(TextSearch.search("(", in: "(a)", options: SearchOptions(regex: true)) == .invalidPattern)
        #expect(
            TextSearch.search("(", in: "(a)", options: SearchOptions()) == .matches([NSRange(location: 0, length: 1)]))
    }

    @Test func emptyQueryAndEmptyMatchesFindNothing() {
        #expect(found("", in: "text").isEmpty)
        #expect(found("x*", in: "abc", SearchOptions(regex: true)).isEmpty)
    }

    @Test func rangesAreUTF16() {
        #expect(found("b", in: "😀b") == [NSRange(location: 2, length: 1)])
    }

    @Test func plainReplacementIsLiteral() {
        let result = TextSearch.replaceAll("a", with: "$1\\n", in: "a-a", options: SearchOptions())
        #expect(result?.edit.applying(to: "a-a") == "$1\\n-$1\\n")
    }

    @Test func regexReplacementUsesGroups() {
        let options = SearchOptions(regex: true)
        let text = "2026-12-13 and 2027-01-02"
        let result = TextSearch.replaceAll("(\\d+)-(\\d+)-(\\d+)", with: "$3.$2.$1", in: text, options: options)
        #expect(result?.count == 2)
        #expect(result?.edit.applying(to: text) == "13.12.2026 and 02.01.2027")
    }

    @Test func replaceAllIsOneEditWithTheCaretBehindIt() throws {
        let text = "xx a yy a zz"
        let result = try #require(TextSearch.replaceAll("a", with: "bcd", in: text, options: SearchOptions()))
        #expect(result.edit.range == NSRange(location: 3, length: 6))
        #expect(result.edit.replacement == "bcd yy bcd")
        #expect(result.edit.selection == NSRange(location: 13, length: 0))
        #expect(result.edit.applying(to: text) == "xx bcd yy bcd zz")
    }

    @Test func replaceAllWithoutMatchesOrWithAnInvalidQueryIsNil() {
        #expect(TextSearch.replaceAll("q", with: "x", in: "abc", options: SearchOptions()) == nil)
        #expect(TextSearch.replaceAll("(", with: "x", in: "abc", options: SearchOptions(regex: true)) == nil)
        #expect(TextSearch.replaceAll("", with: "x", in: "abc", options: SearchOptions()) == nil)
    }

    @Test func replacementOfOneMatch() {
        let options = SearchOptions(regex: true)
        let text = "a1 b2"
        let range = NSRange(location: 3, length: 2)
        #expect(
            TextSearch.replacement(for: range, query: "(\\w)(\\d)", template: "$2$1", in: text, options: options)
                == "2b")
        #expect(
            TextSearch.replacement(
                for: NSRange(location: 1, length: 1), query: "(\\w)(\\d)", template: "x", in: text, options: options)
                == nil)
    }

    @Test func neighborWrapsAround() {
        let matches = [
            NSRange(location: 2, length: 1), NSRange(location: 6, length: 1), NSRange(location: 9, length: 1),
        ]
        #expect(TextSearch.neighbor(of: NSRange(location: 0, length: 0), in: matches, forward: true) == 0)
        #expect(TextSearch.neighbor(of: NSRange(location: 2, length: 1), in: matches, forward: true) == 1)
        #expect(TextSearch.neighbor(of: NSRange(location: 9, length: 1), in: matches, forward: true) == 0)
        #expect(TextSearch.neighbor(of: NSRange(location: 6, length: 1), in: matches, forward: false) == 0)
        #expect(TextSearch.neighbor(of: NSRange(location: 2, length: 1), in: matches, forward: false) == 2)
        #expect(TextSearch.neighbor(of: NSRange(location: 0, length: 0), in: [], forward: true) == nil)
    }

    @Test func startFromTheCaret() {
        let matches = [NSRange(location: 2, length: 1), NSRange(location: 6, length: 1)]
        #expect(TextSearch.start(from: 3, in: matches) == 1)
        #expect(TextSearch.start(from: 7, in: matches) == 0)
        #expect(TextSearch.start(from: 0, in: []) == nil)
    }
}
