import Foundation
import TasksKit
import Testing

@testable import EditorKit

private func context(_ marked: String) -> LinkCompletionContext? {
    let caret = (marked as NSString).range(of: "‸").location
    return TokenCompletion.context(in: marked.replacingOccurrences(of: "‸", with: "") as NSString, caret: caret)
}

private func inserts(_ suggestions: [LinkSuggestion]) -> [String] { suggestions.map(\.insertText) }

@Suite struct TokenContextTests {
    @Test func recurrenceAfterEveryInATask() throws {
        let found = try #require(context("- [ ] water @2026-12-11 every we‸"))
        #expect(found.stage == .recurrence)
        #expect(found.query == "we")
        #expect(found.range == NSRange(location: 30, length: 2))
    }

    @Test func recurrenceWithANumber() throws {
        #expect(try #require(context("- [ ] a every 2 w‸")).query == "2 w")
        #expect(try #require(context("- [ ] a Every ‸")).query == "")
    }

    @Test func everyOutsideATaskOrInTextIsLeftAlone() {
        #expect(context("every ‸") == nil)
        #expect(context("- [ ] a, every‸") == nil)
        #expect(context("- [ ] I every day thing ‸") == nil)
    }

    @Test func nothingIsSuggestedInAComment() {
        #expect(context("- [ ] a %% every ‸ %%") == nil)
        #expect(context("%% start\n- [ ] every d‸\nend %%") == nil)
        #expect(context("%% start #ta‸ %%") == nil)
    }

    @Test func tagAfterHash() throws {
        let found = try #require(context("- [ ] a #pro‸ b"))
        #expect(found.stage == .tag)
        #expect(found.query == "pro")
        #expect(found.range == NSRange(location: 9, length: 3))
    }

    @Test func nestedTagKeepsItsSlash() throws {
        #expect(try #require(context("text #proj/no‸")).query == "proj/no")
    }

    @Test func headingsNumbersAndLinksAreNotTags() {
        #expect(context("#‸") == nil)
        #expect(context("> #‸") == nil)
        #expect(context("## ‸") == nil)
        #expect(context("see #1‸") == nil)
        #expect(context("[[Note#Head‸") == nil)
        #expect(context("http://a.b/c#frag‸") == nil)
    }

    @Test func emptyHashAfterTextOffersAllTags() throws {
        #expect(try #require(context("text #‸")).query == "")
    }
}

@Suite struct RecurrenceSuggestionTests {
    @Test func emptyQueryOffersTheUnitsAndDays() {
        let found = inserts(TokenCompletion.recurrenceSuggestions(query: ""))
        #expect(Array(found.prefix(4)) == ["day", "week", "month", "year"])
        #expect(found.contains("2 weeks"))
        #expect(found.contains("mon"))
    }

    @Test func narrowsByThePrefix() {
        #expect(inserts(TokenCompletion.recurrenceSuggestions(query: "we")) == ["week", "wed"])
        #expect(inserts(TokenCompletion.recurrenceSuggestions(query: "MO")).first == "month")
    }

    @Test func numberOffersUnits() {
        #expect(
            inserts(TokenCompletion.recurrenceSuggestions(query: "3")) == ["3 days", "3 weeks", "3 months", "3 years"])
        #expect(inserts(TokenCompletion.recurrenceSuggestions(query: "2 w")) == ["2 weeks"])
        #expect(inserts(TokenCompletion.recurrenceSuggestions(query: "1")).first == "1 day")
    }

    @Test func listOfDaysOffersTheOthers() {
        let found = inserts(TokenCompletion.recurrenceSuggestions(query: "mon,t"))
        #expect(found == ["mon,tue", "mon,thu"])
        #expect(!inserts(TokenCompletion.recurrenceSuggestions(query: "mon,")).contains("mon,mon"))
    }

    @Test func everySuggestionIsInTheGrammar() throws {
        for query in ["", "2", "mon,"] {
            for suggestion in TokenCompletion.recurrenceSuggestions(query: query) {
                let item = try #require(TaskItem.parse(line: "- [ ] a every " + suggestion.insertText))
                #expect(item.recurrence != nil, "\(suggestion.insertText)")
            }
        }
    }
}

@Suite struct TagSuggestionTests {
    private let tags = [
        EditorTag(name: "kolo", count: 4), EditorTag(name: "projekty/note62", count: 3),
        EditorTag(name: "projekty/dum", count: 5), EditorTag(name: "Zahrada", count: 1),
        EditorTag(name: "nakup", count: 9),
    ]

    @Test func emptyQueryOrdersByCount() {
        let found = inserts(TokenCompletion.tagSuggestions(query: "", tags: tags))
        #expect(found.prefix(3) == ["nakup", "projekty", "projekty/dum"])
    }

    @Test func filtersByPrefixWithoutDiacriticsOrCase() {
        #expect(inserts(TokenCompletion.tagSuggestions(query: "za", tags: tags)) == ["Zahrada"])
        #expect(inserts(TokenCompletion.tagSuggestions(query: "ZAH", tags: tags)) == ["Zahrada"])
    }

    @Test func nestedTagsAreOfferedLevelByLevel() {
        #expect(
            inserts(TokenCompletion.tagSuggestions(query: "pro", tags: tags)) == [
                "projekty", "projekty/dum", "projekty/note62",
            ])
        #expect(inserts(TokenCompletion.tagSuggestions(query: "projekty/n", tags: tags)) == ["projekty/note62"])
        #expect(inserts(TokenCompletion.tagSuggestions(query: "note", tags: tags)) == ["projekty/note62"])
    }

    @Test func parentCountsTheChildren() {
        let parent = TokenCompletion.tagSuggestions(query: "projekty", tags: tags).first
        #expect(parent?.detail == "8")
        #expect(parent?.title == "#projekty")
    }

    @Test func noTagsNoSuggestions() {
        #expect(TokenCompletion.tagSuggestions(query: "", tags: []).isEmpty)
    }
}

@Suite struct TokenAcceptTests {
    private func accept(_ marked: String, tags: [EditorTag] = [], pick: Int = 0) throws -> String {
        let caret = (marked as NSString).range(of: "‸").location
        let text = marked.replacingOccurrences(of: "‸", with: "") as NSString
        let found = try #require(TokenCompletion.context(in: text, caret: caret))
        let list =
            found.stage == .tag
            ? TokenCompletion.tagSuggestions(query: found.query, tags: tags)
            : TokenCompletion.recurrenceSuggestions(query: found.query)
        let edit = LinkCompletion.edit(accepting: list[pick], in: found)
        return Marked(text: edit.applying(to: text as String), selection: edit.selection).rendered(caret: "‸")
    }

    @Test func acceptingARecurrence() throws {
        #expect(try accept("- [ ] a every we‸") == "- [ ] a every week‸")
        #expect(try accept("- [ ] a every 2 w‸ b") == "- [ ] a every 2 weeks‸ b")
    }

    @Test func acceptingATagReplacesTheWholeWord() throws {
        let tags = [EditorTag(name: "kolo", count: 2)]
        #expect(try accept("text #ko‸lo more", tags: tags) == "text #kolo‸ more")
    }
}
