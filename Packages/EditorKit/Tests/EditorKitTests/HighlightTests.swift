import Foundation
import MarkdownKit
import TasksKit
import Testing

@testable import EditorKit

/// The styled pieces of a text: what each run covers and how it looks.
private func styled(_ text: String) -> [(text: String, style: TextStyle)] {
    let model = SyntaxModel(text)
    let units = Array(text.utf16)
    return StylePlanner.runs(for: model.tokens, in: 0..<units.count).map {
        (String(decoding: units[$0.range], as: UTF16.self), $0.style)
    }
}

/// The style of the character where `piece` first occurs in `text`.
private func style(of piece: String, in text: String) -> TextStyle? {
    let offset = (text as NSString).range(of: piece).location
    guard offset != NSNotFound else { return nil }
    let model = SyntaxModel(text)
    return StylePlanner.runs(for: model.tokens, in: 0..<text.utf16.count).first { $0.range.contains(offset) }?.style
}

@Suite struct StyleTableTests {
    @Test func headings() {
        let heading = style(of: "Title", in: "# Title")
        #expect(heading?.bold == true)
        #expect(heading?.sizeScale == 1.3)
        #expect(heading?.foreground == .editorHeading)
        #expect(style(of: "#", in: "# Title")?.foreground == .syntaxMarker)
        #expect(style(of: "Two", in: "## Two")?.sizeScale == 1.11)
        #expect(style(of: "Three", in: "### Three")?.sizeScale == 1.05)
        #expect(style(of: "Four", in: "#### Four")?.sizeScale == 1.0)
    }

    @Test func markersAreGrayAndTheTextIsStyled() {
        let runs = styled("a **bold** b")
        #expect(runs.map(\.text) == ["**", "bold", "**"])
        #expect(runs[0].style.foreground == .syntaxMarker)
        #expect(runs[1].style.bold)
        #expect(runs[1].style.foreground == .syntaxStrong)
    }

    @Test func nestedStylesAreMerged() {
        let nested = styled("***both***")
        let inner = nested.first { $0.text == "both" }
        #expect(inner?.style.bold == true)
        #expect(inner?.style.italic == true)
    }

    @Test func inlineElements() {
        #expect(style(of: "it", in: "x *it* y")?.italic == true)
        #expect(style(of: "gone", in: "x ~~gone~~ y")?.strikethrough == true)
        #expect(style(of: "mark", in: "x ==mark== y")?.background == .highlightBG)
        #expect(style(of: "mark", in: "x ==mark== y")?.followsHighlightBold == true)
        #expect(style(of: "code", in: "x `code` y")?.background == .codeBG)
        #expect(style(of: "[[", in: "x [[Note]] y")?.foreground == .syntaxLink)
        #expect(style(of: "Note", in: "x [[Note]] y")?.foreground == .syntaxLink)
        #expect(style(of: "%% hidden %%", in: "x %% hidden %% y")?.italic == true)
    }

    @Test func chips() {
        #expect(style(of: "#tag", in: "text #tag")?.chip == .tag)
        #expect(style(of: "@2026-12-11 09:30", in: "text @2026-12-11 09:30")?.chip == .date)
        #expect(style(of: "x]", in: "a [x]{.badge .green}")?.chip == .badge)
    }

    @Test func tasks() {
        let open = styled("- [ ] open")
        #expect(open.first { $0.text == "[ ]" }?.style.foreground == .checkboxBorder)
        #expect(style(of: "open", in: "- [ ] open")?.foreground == nil)
        #expect(style(of: "[@]", in: "- [@] doing")?.foreground == .accent)
        #expect(style(of: "[@]", in: "- [@] doing")?.bold == true)
        #expect(style(of: "[x]", in: "- [x] finished")?.foreground == .syntaxStrikethrough)
        #expect(style(of: "[x]", in: "- [x] finished")?.strikethrough == true)
        #expect(style(of: "[-]", in: "- [-] dropped")?.strikethrough == true)
        #expect(style(of: "finished", in: "- [x] finished")?.foreground == .syntaxStrikethrough)
        #expect(style(of: "dropped", in: "- [-] dropped")?.strikethrough == true)
        #expect(style(of: "!!", in: "- [ ] a !!")?.foreground == .syntaxPriority)
    }

    @Test func nothingHighlightedInCode() {
        let text = "```swift\nlet a = \"#tag @2026-12-11 [[x]]\"\n```"
        let runs = styled(text)
        #expect(runs.allSatisfy { $0.style.chip == nil })
        #expect(runs.first { $0.text.contains("let a") }?.style.background == nil)
        #expect(style(of: "swift", in: text)?.foreground == .syntaxCodeLanguage)
    }

    @Test func frontmatterAndCallouts() {
        let text = "---\ntitle: A\n---\n\n> [!warning] Careful\n> text"
        #expect(style(of: "title", in: text)?.foreground == .syntaxFrontmatterKey)
        #expect(styled(text).allSatisfy { $0.style.background == nil })
        #expect(styled(text).contains { $0.style.inCallout })
        #expect(styled(text).contains { $0.style.foreground == .syntaxCallout })
    }

    @Test func plainTextHasNoRuns() {
        #expect(styled("just words\nand more words").isEmpty)
        #expect(styled("").isEmpty)
    }

    @Test func runsAreOrderedAndDoNotOverlap() {
        let text = """
            # Heading with #tag and **bold `code` text**

            - [ ] task @2026-12-11 !! with [[link|alias]] and ==mark==
            > quote with *emphasis*
            | a | b |
            | --- | --- |
            | **c** | d |
            """
        let runs = StylePlanner.runs(for: SyntaxModel(text).tokens, in: 0..<text.utf16.count)
        for (earlier, later) in zip(runs, runs.dropFirst()) {
            #expect(earlier.range.upperBound <= later.range.lowerBound)
            #expect(!earlier.range.isEmpty)
        }
    }

    @Test func aRangeLimitsTheRuns() {
        let text = "**one** and **two**"
        let model = SyntaxModel(text)
        let runs = StylePlanner.runs(for: model.tokens(in: 12..<19), in: 12..<19)
        #expect(runs.first?.range.lowerBound == 12)
        #expect(runs.last?.range.upperBound == 19)
    }
}

@Suite struct HangingIndentTests {
    @Test func continuationLinesStartUnderTheText() {
        let text = "- item\n    - nested\n- [ ] task\n1. one\n> - quoted\nplain"
        let tokens = SyntaxModel(text).tokens
        let string = text as NSString
        let indents = StylePlanner.hangingIndents(for: tokens) {
            string.lineRange(for: NSRange(location: $0, length: 0)).location
        }
        #expect(indents.map(\.columns) == [2, 6, 6, 3, 4])
    }
}

@Suite struct SyntaxModelTests {
    @Test func theLineKindOfTheCaretLine() {
        let text = "---\nk: v\n---\n\ntext\n\n```\ncode\n```\n\n| a | b |\n| - | - |\n| 1 | 2 |\n\n    indented\n"
        let model = SyntaxModel(text)
        let string = text as NSString
        func kind(_ needle: String) -> LineKind {
            let line = string.lineRange(for: NSRange(location: string.range(of: needle).location, length: 0))
            return model.lineKind(in: line.location..<(line.location + line.length))
        }
        #expect(kind("k: v") == .frontmatter)
        #expect(kind("text") == .plain)
        #expect(kind("code") == .code)
        #expect(kind("| 1 |") == .table)
        #expect(kind("| a |") == .table)
        #expect(kind("indented") == .code)
        #expect(model.lineKind(in: 0..<0) == .plain)
    }

    @Test func theLinesOfAMathBlockAreNotText() {
        let text = "a\n\n$$\n- [ ] x @2026-12-11\n$$\n\n- [ ] y\n\n$$ open\n- [ ] z\n"
        let model = SyntaxModel(text)
        let string = text as NSString
        func kind(_ needle: String) -> LineKind {
            let line = string.lineRange(for: NSRange(location: string.range(of: needle).location, length: 0))
            return model.lineKind(in: line.location..<(line.location + line.length))
        }
        #expect(kind("- [ ] x") == .code)
        #expect(kind("- [ ] y") == .plain)
        // A block that is never closed is text.
        #expect(kind("- [ ] z") == .plain)
        #expect(kind("$$ open") == .plain)
    }

    @Test func theEmptyLastLineBelongsToTheOpenBlock() {
        func kind(_ text: String) -> LineKind {
            let length = text.utf16.count
            return SyntaxModel(text).lineKind(in: length..<length)
        }
        #expect(kind("```\ncode\n") == .code)
        #expect(kind("```\n") == .code)
        #expect(kind("```\ncode\n```\n") == .plain)
        #expect(kind("text\n") == .plain)
        #expect(kind("| a | b |\n| - | - |\n| 1 | 2 |\n") == .table)
        #expect(kind("") == .plain)
        // Asking does not change the model.
        var model = SyntaxModel("```\n")
        _ = model.lineKind(in: 4..<4)
        #expect(model.length == 4)
        model.replace(4..<4, with: "x")
        #expect(model.tokens == SyntaxModel("```\nx").tokens)
    }

    @Test func editsGiveTheTokensOfAFreshPass() {
        var model = SyntaxModel("# A\n\ntext #tag\n")
        var text = "# A\n\ntext #tag\n"
        let edits: [(Range<Int>, String)] = [
            (3..<3, " **b**"), (0..<0, "```\n"), (4..<4, "code\n"), (0..<4, ""), (2..<2, "\n---\n"), (10..<14, "%% x"),
        ]
        for (range, replacement) in edits {
            let upper = min(range.upperBound, text.utf16.count)
            let lower = min(range.lowerBound, upper)
            model.replace(lower..<upper, with: replacement)
            text = (text as NSString).replacingCharacters(
                in: NSRange(location: lower, length: upper - lower), with: replacement)
            #expect(model.tokens == SyntaxModel(text).tokens)
            #expect(model.length == text.utf16.count)
        }
    }
}

@Suite struct DateChipTests {
    @Test func theDefaultCalendarIsGregorian() {
        #expect(DateChip.parse("@2026-12-11") != nil)
        let parsed = DateChip.parse("@2026-12-11")
        #expect(parsed.map { Calendar.gregorianLocal.component(.year, from: $0) } == 2026)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    @Test func parsesDatesAndTimes() throws {
        let day = try #require(DateChip.parse("@2026-12-11", calendar: calendar))
        let withTime = try #require(DateChip.parse("@2026-12-11 09:30", calendar: calendar))
        #expect(withTime.timeIntervalSince(day) == 9.5 * 3600)
        #expect(DateChip.parse("2026-12-11", calendar: calendar) == day)
    }

    @Test(arguments: ["@2026-13-01", "@2026-02-30", "@tomorrow", "@2026-12", "@2026-12-11 25:00", "@2026-12-11 9", ""])
    func rejectsWhatIsNotADate(text: String) {
        #expect(DateChip.parse(text, calendar: calendar) == nil)
    }

    @Test func urgency() throws {
        let now = try #require(DateChip.parse("@2026-12-11 12:00", calendar: calendar))
        let yesterday = try #require(DateChip.parse("@2026-12-10", calendar: calendar))
        let today = try #require(DateChip.parse("@2026-12-11", calendar: calendar))
        let tomorrow = try #require(DateChip.parse("@2026-12-12", calendar: calendar))
        #expect(DateChip.urgency(of: yesterday, now: now, calendar: calendar) == .overdue)
        #expect(DateChip.urgency(of: today, now: now, calendar: calendar) == .today)
        #expect(DateChip.urgency(of: tomorrow, now: now, calendar: calendar) == .later)
    }

    @Test func aTimeInTheSkippedHourIsClassifiedAsWritten() throws {
        // 2026-03-29 02:30 does not exist in Prague (02:00 jumps to 03:00): at 03:15 the written time is past.
        var prague = Calendar(identifier: .gregorian)
        prague.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
        let now = try #require(
            prague.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 3, minute: 15)))
        #expect(DateChip.urgency(ofText: "@2026-03-29 02:30", now: now, calendar: prague) == .overdue)
        #expect(DateChip.urgency(ofText: "@2026-03-29 03:30", now: now, calendar: prague) == .today)
        #expect(DateChip.due(ofText: "@2026-03-29 02:30")?.time == TaskTime(hour: 2, minute: 30))
        #expect(DateChip.due(ofText: "@2026-12-11 25:00") == nil)
    }

    @Test func aTimeThatHasComeIsOverdueToday() throws {
        let evening = "@2026-12-11 20:00"
        let at = { (text: String) in try #require(DateChip.parse(text, calendar: calendar)) }
        // before the time: today; from the minute on: overdue, like in the task views
        #expect(DateChip.urgency(ofText: evening, now: try at("@2026-12-11 19:59"), calendar: calendar) == .today)
        #expect(DateChip.urgency(ofText: evening, now: try at("@2026-12-11 20:00"), calendar: calendar) == .overdue)
        #expect(DateChip.urgency(ofText: evening, now: try at("@2026-12-11 21:00"), calendar: calendar) == .overdue)
        // a date alone is today the whole day
        #expect(DateChip.urgency(ofText: "@2026-12-11", now: try at("@2026-12-11 23:59"), calendar: calendar) == .today)
        #expect(
            DateChip.urgency(ofText: "@2026-12-12 08:00", now: try at("@2026-12-11 23:59"), calendar: calendar)
                == .later)
        #expect(
            DateChip.urgency(ofText: "@2026-12-10 23:59", now: try at("@2026-12-11 00:00"), calendar: calendar)
                == .overdue)
        #expect(DateChip.urgency(ofText: "@nonsense", calendar: calendar) == nil)
    }
}
