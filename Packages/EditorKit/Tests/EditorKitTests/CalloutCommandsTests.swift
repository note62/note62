import Foundation
import Testing

@testable import EditorKit

@Suite struct CalloutCommandsTests {
    private func span(_ text: String, at location: Int = 3) -> CalloutSpan? {
        CalloutCommands.span(in: text as NSString, at: location)
    }

    /// The text after the edit; the text itself when there is no edit.
    private func apply(_ edit: TextEdit?, to text: String) -> String {
        guard let edit else { return text }
        return (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    @Test func findsTheMarkerAndWhatItSays() throws {
        let text = "> [!Něco]{.red.home}- Nadpis\n> tělo"
        let found = try #require(span(text))
        #expect(found.name == "Něco" && found.color == "red" && found.icon == "home")
        #expect((text as NSString).substring(with: found.nameRange) == "[!Něco]")
        #expect((text as NSString).substring(with: try #require(found.attributesRange)) == "{.red.home}")
        #expect((text as NSString).substring(with: found.range) == "[!Něco]{.red.home}-")
        // at the start and at the end of the marker, not in the title and not in the body
        #expect(span(text, at: 2) != nil && span(text, at: found.range.location + found.range.length) != nil)
        #expect(span(text, at: 24) == nil && span(text, at: 32) == nil)
    }

    @Test func readsTheDefaultsOfABuiltInType() throws {
        let tip = try #require(span("> [!tip]\n> x"))
        #expect(tip.color == "green" && tip.icon == "lightbulb" && tip.attributesRange == nil)
        let own = try #require(span("> [!Trhni si]\n> x"))
        #expect(own.color == "blue" && own.icon == nil)
        let empty = try #require(span("> [!tip]{}\n> x"))
        #expect(empty.icon == nil && empty.attributesRange != nil)
    }

    @Test func isNoMarkerWhereTheCalloutIsNone() {
        for text in [
            "[!tip]", "- [!tip]", "> text [!tip]", "> [!tip]x", "> [!]", "> [! ]", "> [!tip]{.red", "> [!tip]{.red}x",
            "```\ntext",
        ] {
            #expect(span(text, at: min(3, (text as NSString).length)) == nil, "\(text)")
        }
        // a callout in a list item and in a nested quote
        #expect(span("- > [!tip]\n  > x", at: 5) != nil && span("> > [!tip]", at: 5) != nil)
    }

    @Test func aColorForABuiltInTypeWithoutBracesKeepsTheDefaultIconExplicitly() throws {
        let text = "> [!tip] Titulek\n> x"
        let edit = CalloutCommands.setColor(try #require(span(text)), to: "red")
        #expect(apply(edit, to: text) == "> [!tip]{.red.lightbulb} Titulek\n> x")
    }

    @Test func aColorForAnOwnNameHasNoIcon() throws {
        let text = "> [!Trhni si]\n> x"
        #expect(
            apply(CalloutCommands.setColor(try #require(span(text)), to: "green"), to: text)
                == "> [!Trhni si]{.green}\n> x")
    }

    @Test func aColorChangesOnlyTheColorOfTheBraces() throws {
        let text = "> [!tip]{.blue.home}+ T\n> x"
        #expect(
            apply(CalloutCommands.setColor(try #require(span(text)), to: "red"), to: text)
                == "> [!tip]{.red.home}+ T\n> x")
        // no icon stays no icon; a class that is neither stays
        let plain = "> [!tip]{}\n> x"
        #expect(
            apply(CalloutCommands.setColor(try #require(span(plain)), to: "red"), to: plain) == "> [!tip]{.red}\n> x")
        let other = "> [!tip]{.home.mine .blue}\n> x"
        #expect(
            apply(CalloutCommands.setColor(try #require(span(other)), to: "red"), to: other)
                == "> [!tip]{.red.home.mine}\n> x")
    }

    @Test func anIconKeepsTheDefaultColorWhenNoneIsWritten() throws {
        let text = "> [!tip]\n> x"
        #expect(
            apply(CalloutCommands.setIcon(try #require(span(text)), to: "home"), to: text) == "> [!tip]{.home}\n> x")
        let colored = "> [!tip]{.blue}\n> x"
        #expect(
            apply(CalloutCommands.setIcon(try #require(span(colored)), to: "home"), to: colored)
                == "> [!tip]{.blue.home}\n> x")
    }

    @Test func noIconIsAnEmptyBraceOrTheColorAlone() throws {
        let text = "> [!tip]\n> x"
        #expect(apply(CalloutCommands.setIcon(try #require(span(text)), to: nil), to: text) == "> [!tip]{}\n> x")
        let colored = "> [!tip]{.blue.home}\n> x"
        #expect(
            apply(CalloutCommands.setIcon(try #require(span(colored)), to: nil), to: colored) == "> [!tip]{.blue}\n> x")
    }

    @Test func theResultReadsBackAsChosen() throws {
        var text = "> [!question] Q\n> x"
        text = apply(CalloutCommands.setColor(try #require(span(text)), to: "purple"), to: text)
        var found = try #require(span(text))
        #expect(found.color == "purple" && found.icon == "circle-help")
        text = apply(CalloutCommands.setIcon(found, to: "star"), to: text)
        found = try #require(span(text))
        #expect(found.color == "purple" && found.icon == "star")
        #expect(text == "> [!question]{.purple.star} Q\n> x")
    }

    @Test func theCaretEndsBehindTheBraces() throws {
        let text = "> [!tip] T\n> x"
        let found = try #require(span(text))
        let edit = try #require(CalloutCommands.setColor(found, to: "red"))
        #expect(edit.selection == NSRange(location: ("> [!tip]{.red.lightbulb}" as NSString).length, length: 0))
    }

    @Test func choosingWhatTheCalloutHasWritesNothing() throws {
        let tip = try #require(span("> [!tip]\n> x"))
        #expect(CalloutCommands.setColor(tip, to: "green") == nil)
        #expect(CalloutCommands.setIcon(tip, to: "lightbulb") == nil)
        let none = try #require(span("> [!tip]{}\n> x"))
        #expect(CalloutCommands.setIcon(none, to: nil) == nil)
        #expect(CalloutCommands.setColor(none, to: "red") != nil)
    }

    @Test func aSecondColorOrIconIsDroppedByTheChange() throws {
        let text = "> [!tip]{.blue.red.home.star}\n> x"
        let found = try #require(span(text))
        #expect(found.color == "blue" && found.icon == "home")
        #expect(apply(CalloutCommands.setIcon(found, to: nil), to: text) == "> [!tip]{.blue}\n> x")
        #expect(apply(CalloutCommands.setColor(found, to: "red"), to: text) == "> [!tip]{.red.home}\n> x")
    }

    @Test func wordsWithoutADotStay() throws {
        let text = "> [!tip]{.red foo #id .mine}\n> x"
        let found = try #require(span(text))
        #expect(
            apply(CalloutCommands.setColor(found, to: "blue"), to: text)
                == "> [!tip]{.blue.mine foo #id}\n> x")
    }

    @Test func isNoCalloutWhenTheQuoteStartedOnTheLineBefore() throws {
        #expect(span("> text\n> [!tip]", at: 12) == nil)
        #expect(span("> text\n> [!tip]\n> x", at: 12) == nil)
        #expect(span("text\n> [!tip]", at: 9) != nil)
        #expect(span("> a\n\n> [!tip]", at: 9) != nil)
        // a callout nested in a quote starts a quote of its own
        #expect(span("> text\n> > [!tip]", at: 14) != nil)
        #expect(span("> [!note]\n> > [!tip]", at: 16) != nil)
        // the line before may be a list item with a quote
        #expect(span("- > text\n  > [!tip]", at: 16) == nil)
        #expect(span("1. > text\n   > [!tip]", at: 18) == nil)
        // a new list item starts a new quote, a callout, however it looks before
        #expect(span("- > [!note]\n- > [!tip]", at: 16) != nil)
        #expect(span("1. > [!note]\n2. > [!tip]", at: 19) != nil)
        #expect(span("1) > text\n2) > [!tip]", at: 17) != nil)
        #expect(span("- > [!note]\n  - > [!tip]", at: 19) != nil)
        #expect(span("- > [!note]\n  > [!tip]", at: 19) == nil)
        #expect(span("> - > [!a]\n> - > [!b]", at: 17) != nil)
        // and two quotes of the same depth in a row are one quote
        #expect(span("> [!note]\n> [!tip]", at: 14) == nil)
    }

    @Test func theNameIsTrimmedLikeThePreviewDoes() {
        // U+FEFF and the no-break space are white space for the preview, U+0085 is not
        #expect(
            span("> [!\u{FEFF}]\n> x") == nil && span("> [!\u{00A0}]\n> x") == nil && span("> [!\u{2028}]\n> x") == nil)
    }
}
