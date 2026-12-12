import Foundation
import TasksKit
import Testing

@testable import EditorKit

private let edgeToday = TaskDate(year: 2026, month: 12, day: 11)!

private func edgeSplit(_ marked: String) -> (NSString, Int) {
    let caret = (marked as NSString).range(of: "‸").location
    return (marked.replacingOccurrences(of: "‸", with: "") as NSString, caret)
}

@Suite struct DateEditEdgeTests {
    @Test func quoteTaskExistingDate() throws {
        let (text, caret) = edgeSplit("> - [ ] 😀 a @2026-12-11 09:30‸ every week")
        let ctx = try #require(DatePicking.existingContext(in: text, at: caret))
        #expect(text.substring(with: ctx.range) == "@2026-12-11 09:30")
        #expect(ctx.allowsRecurrence)
        let value = DatePickerValue(
            date: TaskDate(year: 2026, month: 12, day: 12)!, time: nil, recurrence: .interval(count: 1, unit: .week))
        let edit = try #require(DatePicking.edit(applying: value, in: ctx, text: text))
        #expect(edit.applying(to: text as String) == "> - [ ] 😀 a @2026-12-12 every week")
    }

    @Test func crlfTyping() throws {
        let (text, caret) = edgeSplit("- [ ] 😀 a @zít‸\r\nnext")
        let ctx = try #require(DatePicking.typingContext(in: text, caret: caret))
        let value = DatePickerValue(date: edgeToday, time: nil, recurrence: .interval(count: 1, unit: .week))
        let edit = try #require(DatePicking.edit(applying: value, in: ctx, text: text))
        #expect(edit.applying(to: text as String) == "- [ ] 😀 a @2026-12-11 every week\r\nnext")
        #expect(edit.selection == NSRange(location: ("- [ ] 😀 a @2026-12-11" as NSString).length, length: 0))
    }

    @Test func secondLineEdit() throws {
        let (text, caret) = edgeSplit("first 😀\n- [ ] a @zí‸ #tag ^id")
        let ctx = try #require(DatePicking.typingContext(in: text, caret: caret))
        let value = DatePickerValue(
            date: edgeToday, time: TaskTime(hour: 9, minute: 5), recurrence: .interval(count: 2, unit: .week))
        let edit = try #require(DatePicking.edit(applying: value, in: ctx, text: text))
        #expect(edit.applying(to: text as String) == "first 😀\n- [ ] a @2026-12-11 09:05 #tag every 2 weeks ^id")
    }

    @Test func existingDateTaskRecurrenceRemoval() throws {
        let (text, caret) = edgeSplit("- [ ] x @2026-12-11‸ every mon,thu #a")
        let ctx = try #require(DatePicking.existingContext(in: text, at: caret))
        let value = DatePickerValue(date: edgeToday, time: nil, recurrence: nil)
        let edit = try #require(DatePicking.edit(applying: value, in: ctx, text: text))
        #expect(edit.applying(to: text as String) == "- [ ] x @2026-12-11 #a")
    }

    @Test func tagsCaseAndDiacriticsStayDistinct() {
        let tags = [
            EditorTag(name: "Kolo", count: 1), EditorTag(name: "kolo", count: 2), EditorTag(name: "café", count: 1),
            EditorTag(name: "cafe", count: 1),
        ]
        let found = TokenCompletion.tagSuggestions(query: "", tags: tags).map(\.insertText)
        #expect(Set(found) == ["Kolo", "kolo", "café", "cafe"])
    }

    @Test func literalTextGetsNoDatePopoverOrTokenCompletion() {
        let (code, codeCaret) = edgeSplit("- [ ] `a @zí‸`")
        #expect(DatePicking.typingContext(in: code, caret: codeCaret - 1) == nil)
        let (link, linkCaret) = edgeSplit("- [ ] [[Note @zí‸]]")
        #expect(DatePicking.typingContext(in: link, caret: linkCaret) == nil)
        let (plain, plainCaret) = edgeSplit("- [ ] a @zí‸")
        #expect(DatePicking.typingContext(in: plain, caret: plainCaret) != nil)
        let (tag, tagCaret) = edgeSplit("- [ ] `a #ko‸`")
        #expect(TokenCompletion.context(in: tag, caret: tagCaret - 1) == nil)
        let (every, everyCaret) = edgeSplit("- [ ] `a every we‸`")
        #expect(TokenCompletion.context(in: every, caret: everyCaret - 1) == nil)
        let (tagPlain, tagPlainCaret) = edgeSplit("- [ ] a #ko‸")
        #expect(TokenCompletion.context(in: tagPlain, caret: tagPlainCaret) != nil)
    }

    @Test func referencesFormulasAndDefinitionsAreLiteralToo() {
        for marked in [
            "- [ ] [a][b] @zí‸", "- [ ] [^note] @zí‸", "$$ x @zí‸ $$", "[lab@zí‸el]: /url", "[a]: /url/@zí‸",
        ] {
            let (text, caret) = edgeSplit(marked)
            let isLiteral = DatePicking.isLiteral(in: text, at: caret - 1)
            // The first two have a space before the `@` after the reference: only the last three are inside.
            #expect(isLiteral == !marked.hasPrefix("- ["), "\(marked)")
        }
        let (formula, formulaCaret) = edgeSplit("- [ ] $$ a @zí‸ $$")
        #expect(DatePicking.typingContext(in: formula, caret: formulaCaret) == nil)
        // `done:` in a definition or a formula is text of it (only a closed formula or definition has tokens).
        #expect(EditorCommands.doneToken(in: "$$ a done:2026-12-11 $$") == nil)
    }

    @Test func aMultilineFormulaIsLiteralInEveryLine() {
        for marked in ["$$\na @zí‸\n$$\n", "$$ a\n  b @zí‸\n$$\n", "$$\n- [ ] a @zí‸\n$$\n"] {
            let (text, caret) = edgeSplit(marked)
            #expect(DatePicking.isLiteral(in: text, at: caret - 1), "\(marked.debugDescription)")
            #expect(DatePicking.typingContext(in: text, caret: caret) == nil, "\(marked.debugDescription)")
        }
        // A `$$` that is never closed is text (docs/02), a closed block ends with its line.
        for marked in ["$$ a\n- [ ] b @zí‸\n", "$$\na\n$$\n- [ ] b @zí‸\n"] {
            let (text, caret) = edgeSplit(marked)
            #expect(!DatePicking.isLiteral(in: text, at: caret - 1), "\(marked.debugDescription)")
            #expect(DatePicking.typingContext(in: text, caret: caret) != nil, "\(marked.debugDescription)")
        }
    }

    @Test func tagIndexIsReusableAndOrderedByCount() {
        let index = TagIndex([
            EditorTag(name: "a/b", count: 1), EditorTag(name: "ab", count: 5), EditorTag(name: "x/ab", count: 2),
        ])
        #expect(index.suggestions(query: "a").map(\.insertText) == ["ab", "a", "a/b", "x/ab"])
        #expect(index.suggestions(query: "a/").map(\.insertText) == ["a/b"])
        #expect(
            index.suggestions(query: "a").count
                == TokenCompletion.tagSuggestions(
                    query: "a",
                    tags: [
                        EditorTag(name: "a/b", count: 1), EditorTag(name: "ab", count: 5),
                        EditorTag(name: "x/ab", count: 2),
                    ]
                ).count)
    }
}
