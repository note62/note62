import Foundation
import Testing

@testable import EditorKit

@Suite struct LinkCompletionContextTests {
    /// The context with the caret at `|` in `marked`.
    private func context(_ marked: String) -> LinkCompletionContext? {
        let caret = (marked as NSString).range(of: "‸").location
        let text = marked.replacingOccurrences(of: "‸", with: "")
        return LinkCompletion.context(in: text as NSString, caret: caret)
    }

    @Test func noteStageAfterTheBrackets() throws {
        let found = try #require(context("See [[Gar‸]] now"))
        #expect(found.stage == .note)
        #expect(found.query == "Gar")
        #expect(found.range == NSRange(location: 6, length: 3))
        #expect(found.trailing == .closing)
        #expect(!found.isEmbed)
    }

    @Test func emptyQueryRightAfterTheBrackets() throws {
        let found = try #require(context("[[‸]]"))
        #expect(found.query.isEmpty)
        #expect(found.range == NSRange(location: 2, length: 0))
    }

    @Test func notClosedLinkIsOpen() throws {
        let found = try #require(context("text [[Gar‸"))
        #expect(found.trailing == .open)
    }

    @Test func embedIsRecognized() throws {
        let found = try #require(context("![[img‸"))
        #expect(found.isEmbed)
        #expect(found.query == "img")
    }

    @Test func headingStageAfterAHash() throws {
        let found = try #require(context("[[Garden#Pl‸]]"))
        #expect(found.stage == .heading(note: "Garden"))
        #expect(found.query == "Pl")
        #expect(found.range == NSRange(location: 9, length: 2))
    }

    @Test func blockStageAfterHashAndCaret() throws {
        let found = try #require(context("[[Garden#^ab‸]]"))
        #expect(found.stage == .block(note: "Garden"))
        #expect(found.query == "ab")
        #expect(found.range == NSRange(location: 10, length: 2))
    }

    @Test func theWholePartAroundTheCaretIsReplaced() throws {
        let found = try #require(context("[[Gar‸den#Plan]]"))
        #expect(found.stage == .note)
        #expect(found.query == "Gar")
        // `den` after the caret goes too, the `#` stays.
        #expect(found.range == NSRange(location: 2, length: 6))
    }

    @Test func aPipeAfterTheCaretKeepsTheLinkOpen() throws {
        let found = try #require(context("[[Gar‸den|text]]"))
        #expect(found.trailing == .alias)
    }

    @Test func noContextOutsideALink() {
        #expect(context("plain ‸ text") == nil)
        #expect(context("[[done]] and ‸") == nil)
        #expect(context("[[a‸b]]") != nil)
        // After the pipe the text of the link is typed: no suggestions.
        #expect(context("[[Note|te‸") == nil)
        // Another line does not count.
        #expect(context("[[open\n‸") == nil)
    }

    @Test func acceptingReplacesTheQueryAndClosesTheLink() throws {
        let text = "See [[Gar‸"
        let caret = (text as NSString).range(of: "‸").location
        let source = text.replacingOccurrences(of: "‸", with: "")
        let found = try #require(LinkCompletion.context(in: source as NSString, caret: caret))
        let edit = LinkCompletion.edit(accepting: LinkSuggestion(kind: .note, title: "Garden"), in: found)
        #expect(edit.applying(to: source) == "See [[Garden]]")
        #expect(edit.selection == NSRange(location: 14, length: 0))
    }

    @Test func acceptingBeforeAnExistingClosingMovesBehindIt() throws {
        let source = "A [[Ga]] b"
        let found = try #require(LinkCompletion.context(in: source as NSString, caret: 6))
        let edit = LinkCompletion.edit(accepting: LinkSuggestion(kind: .note, title: "Garden"), in: found)
        #expect(edit.applying(to: source) == "A [[Garden]] b")
        #expect(edit.selection == NSRange(location: 12, length: 0))
    }

    @Test func acceptingAHeadingKeepsTheNoteAndTheText() throws {
        let source = "[[Garden#Pl‸|text]]"
        let caret = (source as NSString).range(of: "‸").location
        let clean = source.replacingOccurrences(of: "‸", with: "")
        let found = try #require(LinkCompletion.context(in: clean as NSString, caret: caret))
        #expect(found.trailing == .alias)
        let edit = LinkCompletion.edit(accepting: LinkSuggestion(kind: .heading, title: "Plan"), in: found)
        #expect(edit.applying(to: clean) == "[[Garden#Plan|text]]")
        #expect(edit.selection == NSRange(location: 13, length: 0))
    }
}

@Suite struct EditorLinksTests {
    @Test func findsWikilinksEmbedsAndLocalMarkdownLinks() {
        let text = "A [[Garden#Plan|x]] and ![[pic.png]] and [b](B.md) and [web](https://x.org)\n"
        let links = EditorLinks.links(in: text)
        #expect(links.map(\.kind) == [.wikilink, .embed, .markdown])
        #expect(links[0].target == "Garden")
        #expect(links[0].heading == "Plan")
        #expect(links[1].target == "pic.png")
        #expect(links[2].target == "B.md")
        #expect((text as NSString).substring(with: links[0].range) == "[[Garden#Plan|x]]")
    }

    @Test func linksInCodeAreIgnored() {
        #expect(EditorLinks.links(in: "`[[a]]`\n\n```\n[[b]]\n```\n").isEmpty)
    }

    @Test func theLinkUnderAnIndex() {
        let text = "ab [[Note]] cd"
        let links = EditorLinks.links(in: text)
        #expect(EditorLinks.link(at: 5, in: links)?.target == "Note")
        #expect(EditorLinks.link(at: 11, in: links)?.target == "Note")
        #expect(EditorLinks.link(at: 1, in: links) == nil)
        #expect(EditorLinks.link(at: 13, in: links) == nil)
    }
}

@MainActor @Suite struct LinkSessionTests {
    @Test func commandClickOpensTheLinkUnderTheIndex() {
        let session = EditorSession(text: "x [[Note]] y")
        let buffer = StringBuffer()
        session.attach(buffer)
        defer { withExtendedLifetime(buffer) {} }
        var opened: [(String, Bool)] = []
        session.linkOpener = { link, newTab in
            opened.append((link.target, newTab))
            return true
        }
        #expect(session.openLink(at: 5, inNewTab: false))
        #expect(session.openLink(at: 6, inNewTab: true))
        #expect(!session.openLink(at: 0, inNewTab: false))
        #expect(opened.map(\.0) == ["Note", "Note"])
        #expect(opened.map(\.1) == [false, true])
    }

    @Test func withoutAnOpenerNothingHappens() {
        let session = EditorSession(text: "[[Note]]")
        let buffer = StringBuffer()
        session.attach(buffer)
        defer { withExtendedLifetime(buffer) {} }
        #expect(!session.openLink(at: 2, inNewTab: false))
    }

    @Test func onlyUnresolvedAndAmbiguousLinksHaveAState() {
        let session = EditorSession(text: "[[ok]] [[missing]] [[twice]]")
        let buffer = StringBuffer()
        session.attach(buffer)
        defer { withExtendedLifetime(buffer) {} }
        session.linkStateProvider = { link in
            switch link.target {
            case "missing": .unresolved
            case "twice": .ambiguous
            default: .resolved
            }
        }
        let states = session.linkStates()
        #expect(states.map(\.link.target) == ["missing", "twice"])
        #expect(states.map(\.state) == [.unresolved, .ambiguous])
    }

    @Test func suggestionsComeFromTheProviderForTheCaret() throws {
        let session = EditorSession(text: "go [[Ga]]")
        let buffer = StringBuffer()
        session.attach(buffer)
        defer { withExtendedLifetime(buffer) {} }
        var asked: [LinkCompletionContext] = []
        session.suggestionProvider = { context in
            asked.append(context)
            return [LinkSuggestion(kind: .note, title: "Garden")]
        }
        let found = try #require(session.suggestions(at: 7))
        #expect(found.context.query == "Ga")
        #expect(found.suggestions.map(\.title) == ["Garden"])
        #expect(session.suggestions(at: 1) == nil)
        #expect(asked.count == 1)
    }

    @Test func aTypedRecurrenceIsNotOfferedALongerOne() throws {
        for text in ["- [ ] a every mon", "- [ ] a every week", "- [ ] a every 2 weeks"] {
            let session = EditorSession(text: text)
            let buffer = StringBuffer()
            session.attach(buffer)
            defer { withExtendedLifetime(buffer) {} }
            // `every mon` is a valid recurrence: Return must not turn it into `month`.
            #expect(session.suggestions(at: text.utf16.count) == nil, "\(text)")
        }
        let partial = EditorSession(text: "- [ ] a every mo")
        let buffer = StringBuffer()
        partial.attach(buffer)
        defer { withExtendedLifetime(buffer) {} }
        #expect(partial.suggestions(at: 16) != nil)
    }

    @Test func aListOfDaysKeepsOfferingTheNextDay() throws {
        for (text, expected) in [("- [ ] a every mon,", "mon,tue"), ("- [ ] a every mon,t", "mon,tue")] {
            let session = EditorSession(text: text)
            let buffer = StringBuffer()
            session.attach(buffer)
            defer { withExtendedLifetime(buffer) {} }
            let found = try #require(session.suggestions(at: text.utf16.count), "\(text)")
            #expect(found.suggestions.map(\.insertText).contains(expected), "\(text)")
        }
        #expect(TokenCompletion.isCompleteRecurrence("mon,thu"))
        #expect(!TokenCompletion.isCompleteRecurrence("mon,t"))
    }

    @Test func noSuggestionsHidesTheList() {
        let session = EditorSession(text: "[[Zz]]")
        let buffer = StringBuffer()
        session.attach(buffer)
        defer { withExtendedLifetime(buffer) {} }
        session.suggestionProvider = { _ in [] }
        #expect(session.suggestions(at: 4) == nil)
    }

    @Test func acceptingPutsTheSuggestionIntoTheTextAndTellsTheApp() throws {
        let buffer = StringBuffer("go [[Ga")
        let session = EditorSession(text: "go [[Ga")
        session.attach(buffer)
        var accepted: [LinkSuggestion] = []
        session.suggestionAccepted = { accepted.append($0) }
        let context = try #require(LinkCompletion.context(in: "go [[Ga" as NSString, caret: 7))
        let suggestion = LinkSuggestion(kind: .create, title: "Create Gab", insertText: "Gab")
        session.accept(suggestion, in: context)
        #expect(buffer.text == "go [[Gab]]")
        #expect(accepted == [suggestion])
    }
}

@Suite struct EditorLinksDefinitionTests {
    @Test func aDefinitionOverLinesIsMarkedAtItsDestination() {
        let text = "[a][ref]\n\n[ref]:\n  Note.md\n  'title'\n"
        let links = EditorLinks.links(in: text)
        #expect(links.count == 1)
        #expect(links.first.map { (text as NSString).substring(with: $0.range) } == "Note.md")
        // On one line the whole definition is the link, as before.
        let single = "[ref]: Note.md 't'\n"
        let one = EditorLinks.links(in: single)
        #expect(one.first.map { (single as NSString).substring(with: $0.range) } == "[ref]: Note.md 't'")
    }
}
