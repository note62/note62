import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

@Suite struct CalloutCompletionTests {
    /// The context for the caret at `‸` in `marked`.
    private func context(_ marked: String) -> LinkCompletionContext? {
        let caret = (marked as NSString).range(of: "‸").location
        let text = marked.replacingOccurrences(of: "‸", with: "") as NSString
        return CalloutCompletion.context(in: text, caret: caret)
    }

    @Test func opensBehindTheDotOfAClassInTheBraces() throws {
        let found = try #require(context("> [!tip]{.‸"))
        #expect(found.stage == .calloutClass && found.query.isEmpty && found.range == NSRange(location: 10, length: 0))
        let typed = try #require(context("> [!tip]{.bl‸"))
        #expect(typed.query == "bl" && typed.range == NSRange(location: 10, length: 2))
        // The second class, with a quote in a quote and in a list item.
        #expect(context("> [!tip]{.blue.ho‸")?.query == "ho")
        #expect(context("> [!tip]{.blue .ho‸")?.query == "ho")
        #expect(context("> > [!tip]{.h‸")?.query == "h")
        #expect(context("- > [!Něco]{.h‸")?.query == "h")
    }

    @Test func theRestOfTheClassBehindTheCaretIsReplaced() throws {
        let found = try #require(context("> [!tip]{.ho‸me}"))
        #expect(found.query == "ho" && found.range == NSRange(location: 10, length: 4))
    }

    @Test func staysClosedElsewhere() {
        for marked in [
            "> [!tip]{‸", "> [!tip]{.blue}‸", "> [!tip] {.‸", "[!tip]x{.‸", "text {.‸", "> [!tip]{.blue}\n> {.‸",
            "> text\n> [!tip]{.‸",
            "- [!tip]{.‸", "[!tip]{.‸",
            "> [!tip]‸",
        ] {
            #expect(context(marked) == nil, "\(marked)")
        }
    }

    @Test func offersColorsBeforeIconsAndFilters() {
        let all = CalloutCompletion.suggestions(query: "")
        #expect(all.prefix(7).map(\.insertText) == CalloutVocabulary.colors)
        #expect(all.count == TokenCompletion.limit)
        let bl = CalloutCompletion.suggestions(query: "bl").map(\.insertText)
        #expect(bl.first == "blue" && bl.contains("banknote") == false)
        // Starts first, then contains.
        let ho = CalloutCompletion.suggestions(query: "ho").map(\.insertText)
        #expect(ho.first == "home")
        #expect(CalloutCompletion.suggestions(query: "zzz").isEmpty)
    }

    @Test func leavesOutWhatTheBracesHoldAlready() {
        let withColor = CalloutCompletion.suggestions(query: "", written: ".blue").map(\.insertText)
        #expect(Set(withColor).isDisjoint(with: CalloutVocabulary.colors))
        let withIcon = CalloutCompletion.suggestions(query: "", written: ".home").map(\.insertText)
        #expect(Set(withIcon).isDisjoint(with: CalloutVocabulary.icons) && withIcon.contains("red"))
        #expect(CalloutCompletion.suggestions(query: "", written: ".blue .home").isEmpty)
    }

    @Test func acceptingReplacesOnlyTheTypedPartOfTheClass() throws {
        let text = "> [!tip]{.bl" as NSString
        let found = try #require(CalloutCompletion.context(in: text, caret: text.length))
        let edit = LinkCompletion.edit(
            accepting: LinkSuggestion(kind: .calloutClass, title: "blue"), in: found)
        #expect(text.replacingCharacters(in: edit.range, with: edit.replacement) == "> [!tip]{.blue")
        #expect(edit.selection == NSRange(location: 14, length: 0))
    }

    @Test func everySuggestionIsAValidClass() {
        for suggestion in CalloutCompletion.suggestions(query: "") + CalloutCompletion.suggestions(query: "a") {
            let name = suggestion.insertText
            #expect(CalloutVocabulary.colors.contains(name) || CalloutVocabulary.icons.contains(name), "\(name)")
        }
    }
}
