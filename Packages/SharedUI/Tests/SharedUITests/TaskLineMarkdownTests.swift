import Foundation
import TasksKit
import Testing

@testable import SharedUI

struct TaskLineMarkdownTests {
    private typealias Segment = TaskLineMarkdown.Segment

    @Test func plainTextStaysAsItIs() {
        #expect(TaskLineMarkdown.segments("Koupit mléko") == [Segment("Koupit mléko")])
        #expect(TaskLineMarkdown.segments("").isEmpty)
    }

    @Test func wikiLinkShowsTargetWithoutBrackets() {
        #expect(TaskLineMarkdown.plain("Zavolat [[Novák]] zítra") == "Zavolat Novák zítra")
    }

    @Test func wikiLinkShowsLabelWhenThereIsOne() {
        #expect(TaskLineMarkdown.plain("Viz [[Projekty/Zahrada|zahrada]]!") == "Viz zahrada!")
    }

    @Test func emptyLabelFallsBackToTarget() {
        #expect(TaskLineMarkdown.plain("[[Cíl|]]") == "Cíl")
        #expect(TaskLineMarkdown.plain("[[Cíl| ]]") == "Cíl")
    }

    @Test func unclosedWikiLinkStaysAsWritten() {
        #expect(TaskLineMarkdown.plain("Napsat [[Novák") == "Napsat [[Novák")
        #expect(TaskLineMarkdown.plain("[[]] a [[|x]]") == "[[]] a x")
    }

    @Test func markdownLinkShowsItsText() {
        #expect(TaskLineMarkdown.plain("Číst [web](https://example.com/a) dnes") == "Číst web dnes")
        #expect(TaskLineMarkdown.plain("[text](nedokončený") == "[text](nedokončený")
    }

    @Test func boldItalicCodeAndStrike() {
        #expect(
            TaskLineMarkdown.segments("a **b** *c* `d` ~~e~~") == [
                Segment("a "), Segment("b", bold: true), Segment(" "), Segment("c", italic: true), Segment(" "),
                Segment("d", code: true), Segment(" "), Segment("e", strike: true),
            ])
    }

    @Test func formattingCombines() {
        #expect(TaskLineMarkdown.segments("***x***") == [Segment("x", bold: true, italic: true)])
        #expect(
            TaskLineMarkdown.segments("**tučné [[Cíl|odkaz]]**") == [Segment("tučné odkaz", bold: true)])
        #expect(
            TaskLineMarkdown.segments("~~*a* b~~") == [
                Segment("a", italic: true, strike: true), Segment(" b", strike: true),
            ])
    }

    @Test func codeKeepsMarkupLiteral() {
        #expect(TaskLineMarkdown.segments("`**a** [[b]]`") == [Segment("**a** [[b]]", code: true)])
    }

    @Test func unclosedMarkersStayAsWritten() {
        #expect(TaskLineMarkdown.plain("**a") == "**a")
        #expect(TaskLineMarkdown.plain("*a") == "*a")
        #expect(TaskLineMarkdown.plain("~~a") == "~~a")
        #expect(TaskLineMarkdown.plain("`a") == "`a")
        #expect(TaskLineMarkdown.plain("2 * 3 * 4") == "2 * 3 * 4")
    }

    @Test func attributedStringCarriesTheStyle() {
        let text = TaskLineMarkdown.attributed("a **b** ~~c~~")
        #expect(String(text.characters) == "a b c")
        let runs = Array(text.runs)
        #expect(runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        #expect(runs.contains { $0.strikethroughStyle == .single })
    }

    @Test func entryAppearanceFollowsTheState() {
        #expect(TaskEntryAppearance(state: .open) == .active)
        #expect(TaskEntryAppearance(state: .inProgress) == .active)
        #expect(TaskEntryAppearance(state: .done) == .finished)
        #expect(TaskEntryAppearance(state: .cancelled) == .finished)
        #expect(TaskEntryAppearance(state: .open, isPreview: true) == .upcoming)
        #expect(TaskEntryAppearance.finished.isStruckThrough)
        #expect(TaskEntryAppearance.active.showsStripe && !TaskEntryAppearance.active.isMuted)
        #expect(!TaskEntryAppearance.upcoming.isDraggable)
        #expect(TaskEntryAppearance.upcoming.showsRepeatIcon && TaskEntryAppearance.upcoming.hasDashedBorder)
    }

    @Test func undatedColumnWidthIsClamped() {
        #expect(UndatedColumn.clamped(10) == UndatedColumn.minWidth)
        #expect(UndatedColumn.clamped(9999) == UndatedColumn.maxWidth)
        #expect(UndatedColumn.clamped(300) == 300)
        #expect(UndatedColumn.clamped(.nan) == UndatedColumn.defaultWidth)
    }
}
