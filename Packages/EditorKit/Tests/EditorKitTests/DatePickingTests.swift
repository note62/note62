import Foundation
import TasksKit
import Testing

@testable import EditorKit

// 2026-12-11 is a Friday.
private let today = TaskDate(year: 2026, month: 12, day: 11)!

private func date(_ year: Int, _ month: Int, _ day: Int) -> TaskDate { TaskDate(year: year, month: month, day: day)! }

/// The text and the caret at `‸`.
private func split(_ marked: String) -> (NSString, Int) {
    let caret = (marked as NSString).range(of: "‸").location
    return (marked.replacingOccurrences(of: "‸", with: "") as NSString, caret)
}

@Suite struct DateWordTests {
    @Test func resolvesWordsInCzechAndEnglish() {
        #expect(DatePicking.resolve("zítra", today: today) == date(2026, 12, 12))
        #expect(DatePicking.resolve("zitra", today: today) == date(2026, 12, 12))
        #expect(DatePicking.resolve("Tomorrow", today: today) == date(2026, 12, 12))
        #expect(DatePicking.resolve("dnes", today: today) == today)
        #expect(DatePicking.resolve("today", today: today) == today)
        #expect(DatePicking.resolve("po", today: today) == date(2026, 12, 14))
        #expect(DatePicking.resolve("pátek", today: today) == date(2026, 12, 18))
        #expect(DatePicking.resolve("fri", today: today) == date(2026, 12, 18))
        #expect(DatePicking.resolve("2026-12-24", today: today) == date(2026, 12, 24))
        #expect(DatePicking.resolve("petrovi", today: today) == nil)
    }

    @Test func plausibleWordsKeepThePopoverOpen() {
        #expect(DatePicking.isPlausible(""))
        #expect(DatePicking.isPlausible("zí"))
        #expect(DatePicking.isPlausible("tom"))
        #expect(DatePicking.isPlausible("2026-1"))
        #expect(!DatePicking.isPlausible("petrovi"))
        #expect(!DatePicking.isPlausible("zítrax"))
    }

    @Test func parsesTimes() {
        #expect(DatePicking.parseTime("9:30")?.description == "09:30")
        #expect(DatePicking.parseTime("09:30")?.description == "09:30")
        #expect(DatePicking.parseTime("9")?.description == "09:00")
        #expect(DatePicking.parseTime("1745")?.description == "17:45")
        #expect(DatePicking.parseTime("25:00") == nil)
        #expect(DatePicking.parseTime("9:3") == nil)
        #expect(DatePicking.parseTime("abc") == nil)
    }

    @Test func quickChoices() {
        let value = DatePickerValue(date: date(2026, 1, 1), time: TaskTime(hour: 9, minute: 0))
        #expect(DateQuickChoice.today.apply(to: value, today: today)?.date == today)
        #expect(DateQuickChoice.tomorrow.apply(to: value, today: today)?.date == date(2026, 12, 12))
        #expect(DateQuickChoice.inAWeek.apply(to: value, today: today)?.date == date(2026, 12, 18))
        #expect(DateQuickChoice.nextMonday.apply(to: value, today: today)?.date == date(2026, 12, 14))
        // a Monday today: the next one is a week later
        #expect(DateQuickChoice.nextMonday.apply(to: value, today: date(2026, 12, 14))?.date == date(2026, 12, 21))
        #expect(DateQuickChoice.today.apply(to: value, today: today)?.time == value.time)
        #expect(DateQuickChoice.noTime.apply(to: value, today: today)?.time == nil)
        #expect(DateQuickChoice.cancel.apply(to: value, today: today) == nil)
    }
}

@Suite struct DateContextTests {
    @Test func atSignStartsTheTypingContext() throws {
        let (text, caret) = split("- [ ] call @‸")
        let found = try #require(DatePicking.typingContext(in: text, caret: caret))
        #expect(found.origin == .typing)
        #expect(found.range == NSRange(location: 11, length: 1))
        #expect(found.query.isEmpty)
        #expect(found.allowsRecurrence)
    }

    @Test func typedWordIsTheQuery() throws {
        let (text, caret) = split("- [ ] call @zít‸")
        let found = try #require(DatePicking.typingContext(in: text, caret: caret))
        #expect(found.query == "zít")
        #expect(found.range == NSRange(location: 11, length: 4))
    }

    @Test func plainParagraphHasNoRecurrence() throws {
        let (text, caret) = split("Meet @‸")
        #expect(try #require(DatePicking.typingContext(in: text, caret: caret)).allowsRecurrence == false)
    }

    @Test func noPopoverForOtherAtSigns() {
        for marked in [
            "mail me@exa‸", "- [ ] napsat @petrovi‸", "- [ ] @zítra‸ x".replacingOccurrences(of: "‸ x", with: "x‸"),
        ] {
            let (text, caret) = split(marked)
            #expect(DatePicking.typingContext(in: text, caret: caret) == nil, "\(marked)")
        }
    }

    @Test func noPopoverWhereTheParserTakesNoDate() throws {
        // `(@date)` is not a due date for the parser, so the editor must not offer it (docs/07).
        let (text, caret) = split("- [ ] call (@zít‸)")
        #expect(DatePicking.typingContext(in: text, caret: caret) == nil)
        let (spaced, spacedCaret) = split("- [ ] call (a @zít‸)")
        #expect(DatePicking.typingContext(in: spaced, caret: spacedCaret) != nil)
        #expect(TaskItem.parse(line: "- [ ] call (@2026-12-12)")?.due == nil)
    }

    @Test func noPopoverInsideAComment() {
        for marked in [
            "%% poznámka @zít‸ %%", "- [ ] a %% @zít‸ %%", "%% začátek\n@zít‸\nkonec %%",
        ] {
            let (text, caret) = split(marked)
            #expect(DatePicking.typingContext(in: text, caret: caret) == nil, "\(marked)")
        }
        // After the comment is closed the popover works again.
        let (text, caret) = split("%% a %% @zít‸")
        #expect(DatePicking.typingContext(in: text, caret: caret) != nil)
    }

    @Test func existingDateIsFoundByTheCaretInIt() throws {
        let (text, caret) = split("- [ ] call @2026-12-1‸1 09:30 every week")
        let found = try #require(DatePicking.existingContext(in: text, at: caret))
        #expect(found.origin == .existing)
        #expect(found.range == NSRange(location: 11, length: 17))
        #expect(found.existing?.date == date(2026, 12, 11))
        #expect(found.existing?.time == TaskTime(hour: 9, minute: 30))
        #expect(found.existing?.recurrence == .interval(count: 1, unit: .week))
    }

    @Test func noExistingDateInsideAMultilineComment() {
        for marked in ["%% začátek\n@2026-12-1‸1\nkonec %%", "$$\n@2026-12-1‸1\n$$"] {
            let (text, caret) = split(marked)
            #expect(DatePicking.existingContext(in: text, at: caret) == nil, "\(marked)")
        }
        let (text, caret) = split("%% a %%\n@2026-12-1‸1")
        #expect(DatePicking.existingContext(in: text, at: caret) != nil)
    }

    @Test func existingDateInAnIndentedTask() throws {
        let (text, caret) = split("    - [ ] a @2026-12-11‸")
        #expect(DatePicking.existingContext(in: text, at: caret)?.range == NSRange(location: 12, length: 11))
    }

    @Test func completeTypedDateIsNotATypingContext() {
        let (text, caret) = split("- [ ] a @2026-12-11‸")
        #expect(DatePicking.typingContext(in: text, caret: caret) == nil)
        #expect(DatePicking.existingContext(in: text, at: caret) != nil)
    }
}

@Suite struct DateEditTests {
    private func apply(_ marked: String, _ value: DatePickerValue, typing: Bool = true) throws -> String {
        let (text, caret) = split(marked)
        let context = try #require(
            typing
                ? DatePicking.typingContext(in: text, caret: caret) : DatePicking.existingContext(in: text, at: caret))
        let edit = try #require(DatePicking.edit(applying: value, in: context, text: text))
        return Marked(text: edit.applying(to: text as String), selection: edit.selection).rendered(caret: "‸")
    }

    @Test func insertsADateInPlaceOfTheTypedWord() throws {
        let result = try apply("- [ ] call @zít‸", DatePickerValue(date: date(2026, 12, 12)))
        #expect(result == "- [ ] call @2026-12-12‸")
    }

    @Test func insertsATimeWithTheDate() throws {
        let result = try apply("- [ ] call @‸", DatePickerValue(date: today, time: TaskTime(hour: 9, minute: 5)))
        #expect(result == "- [ ] call @2026-12-11 09:05‸")
    }

    @Test func insertsARecurrenceAfterTheDate() throws {
        let value = DatePickerValue(date: today, recurrence: .interval(count: 1, unit: .week))
        let result = try apply("- [ ] call @‸ #kolo", value)
        #expect(result == "- [ ] call @2026-12-11‸ #kolo every week")
    }

    @Test func editsAnExistingDateAndKeepsTheRest() throws {
        let value = DatePickerValue(
            date: date(2026, 12, 24), time: nil, recurrence: .interval(count: 1, unit: .week))
        let result = try apply("- [ ] call @2026-12-1‸1 09:30 every week !!", value, typing: false)
        #expect(result == "- [ ] call @2026-12-24‸ every week !!")
    }

    @Test func removesTheRecurrence() throws {
        let value = DatePickerValue(date: today)
        let result = try apply("- [ ] call @2026-12-1‸1 every week", value, typing: false)
        #expect(result == "- [ ] call @2026-12-11‸")
    }

    @Test func sameValueChangesNothing() throws {
        let (text, caret) = split("- [ ] a @2026-12-11‸")
        let context = try #require(DatePicking.existingContext(in: text, at: caret))
        #expect(DatePicking.edit(applying: try #require(context.existing), in: context, text: text) == nil)
    }

    @Test func plainLineGetsNoRecurrence() throws {
        let value = DatePickerValue(date: today, recurrence: .interval(count: 1, unit: .day))
        #expect(try apply("Meet @‸", value) == "Meet @2026-12-11‸")
    }

    @Test func writtenTextFollowsTheGrammarOfTasksKit() throws {
        let value = DatePickerValue(
            date: date(2026, 12, 24), time: TaskTime(hour: 7, minute: 0), recurrence: .weekdays([.mon, .thu]))
        let result = try apply("> - [ ] a @‸ ^id", value)
        let line = result.replacingOccurrences(of: "‸", with: "")
        let item = try #require(TaskItem.parse(line: line))
        #expect(item.due == TaskDue(date: value.date, time: value.time))
        #expect(item.recurrence == value.recurrence)
        #expect(item.blockID == "id")
        #expect(!item.hasExtraDueDates)
    }

    @Test func editInALaterLineLeavesTheOthers() throws {
        let result = try apply("# T\n\n- [ ] a\n- [ ] b @‸\n", DatePickerValue(date: today))
        #expect(result == "# T\n\n- [ ] a\n- [ ] b @2026-12-11‸\n")
    }
}
