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

    @Test func codeSpanInsideEmphasisDoesNotCloseIt() {
        #expect(
            TaskLineMarkdown.segments("**run `a**b` now**") == [
                Segment("run ", bold: true), Segment("a**b", bold: true, code: true), Segment(" now", bold: true),
            ])
        #expect(
            TaskLineMarkdown.segments("*x `a*b` y*") == [
                Segment("x ", italic: true), Segment("a*b", italic: true, code: true), Segment(" y", italic: true),
            ])
        #expect(TaskLineMarkdown.plain("~~a `~~` b~~") == "a ~~ b")
    }

    @Test func italicCloserMayShareARunWithBoldCloser() {
        #expect(
            TaskLineMarkdown.segments("*a **b***") == [
                Segment("a ", italic: true), Segment("b", bold: true, italic: true),
            ])
        #expect(
            TaskLineMarkdown.segments("*a **b** c*") == [
                Segment("a ", italic: true), Segment("b", bold: true, italic: true), Segment(" c", italic: true),
            ])
        #expect(TaskLineMarkdown.plain("*a **b* c") == "*a **b* c")
    }

    @Test func codeSpanIsMatchedByTheLengthOfItsBacktickRun() {
        #expect(TaskLineMarkdown.segments("``a`b``") == [Segment("a`b", code: true)])
        #expect(TaskLineMarkdown.segments("`` `x` ``") == [Segment("`x`", code: true)])
        #expect(TaskLineMarkdown.plain("`a``b` c") == "a``b c")
        // Markup in a double-backtick span does not close the emphasis around it.
        #expect(
            TaskLineMarkdown.segments("**a ``b`**`` c**") == [
                Segment("a ", bold: true), Segment("b`**", bold: true, code: true), Segment(" c", bold: true),
            ])
        // A run with no partner of the same length is text.
        #expect(TaskLineMarkdown.plain("``a` b") == "``a` b")
        #expect(TaskLineMarkdown.plain("``` a ``") == "``` a ``")
    }

    @Test func backslashEscapesMakePunctuationLiteral() {
        #expect(TaskLineMarkdown.segments("\\*literal\\*") == [Segment("*literal*")])
        #expect(TaskLineMarkdown.plain("\\[\\[Cíl]] a \\`x\\`") == "[[Cíl]] a `x`")
        #expect(TaskLineMarkdown.plain("\\[a](b)") == "[a](b)")
        #expect(TaskLineMarkdown.segments("*a \\* b*") == [Segment("a * b", italic: true)])
        // A backslash before a letter is just a backslash.
        #expect(TaskLineMarkdown.plain("C:\\temp") == "C:\\temp")
    }

    @Test func linkDestinationMayContainBalancedParentheses() {
        let text = "[article](https://en.wikipedia.org/wiki/Swift_(programming_language)) dnes"
        #expect(TaskLineMarkdown.plain(text) == "article dnes")
        #expect(TaskLineMarkdown.plain("[a](x\\)y) b") == "a b")
        #expect(TaskLineMarkdown.plain("[a](x(y) b") == "[a](x(y) b")
    }

    /// Unmatched markers rescan the rest of the text; a long text is not parsed, so one pasted task cannot freeze
    /// the calendar (measured with 10 000 opening brackets: 3.8 s before the limit).
    @Test func longTextIsNotParsedAndStaysFast() {
        let hostile = String(repeating: "[", count: 10_000)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            #expect(TaskLineMarkdown.plain(hostile) == hostile)
            #expect(TaskLineMarkdown.plain(hostile + "**x**") == hostile + "**x**")
        }
        #expect(elapsed < .seconds(1))
        // At the limit, with every kind of unmatched or nested marker.
        for unit in ["[", "[[", "*", "**a ", "~~", "`", "\\", "`*", "*`", "[a](", "**a*"] {
            let text = String(
                String(repeating: unit, count: TaskLineMarkdown.maxLength).prefix(TaskLineMarkdown.maxLength))
            let limitElapsed = clock.measure { _ = TaskLineMarkdown.segments(text) }
            #expect(limitElapsed < .seconds(2), "\(unit)")
        }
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
