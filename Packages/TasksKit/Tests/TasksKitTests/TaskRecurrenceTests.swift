import Foundation
import Testing

@testable import TasksKit

private func date(_ s: String) -> TaskDate { TaskDate(s)! }

private func instant(_ iso: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: iso)!
}

private func next(_ recurrence: TaskRecurrence, after base: String, floor: String) -> String? {
    recurrence.nextOccurrence(after: date(base), notBefore: date(floor))?.description
}

private func complete(_ note: String, line: Int = 0, today: String = "2026-12-10") -> TaskCompletion? {
    TaskItem.completeRecurring(in: note, line: line, today: date(today))
}

// MARK: Date arithmetic

@Test func dayNumbersRoundTrip() {
    #expect(date("1970-01-01").dayNumber == 0)
    #expect(date("1969-12-31").dayNumber == -1)
    #expect(date("2000-03-01").dayNumber == 11_017)
    var day = date("0001-01-01")
    var count = 0
    // every day of the supported range, spot-checked: consecutive days differ by one and convert back
    while count < 4000, let following = day.adding(days: 1) {
        #expect(following.dayNumber == day.dayNumber + 1)
        #expect(TaskDate(dayNumber: following.dayNumber) == following)
        day = following
        count += 1
    }
    // the whole supported range converts back and forth
    for number in stride(from: -719_162, through: 2_932_896, by: 997) {
        #expect(TaskDate(dayNumber: number)?.dayNumber == number)
    }
    #expect(TaskDate(dayNumber: -719_162) == date("0001-01-01"))
    #expect(TaskDate(dayNumber: 2_932_896) == date("9999-12-31"))
    #expect(TaskDate(dayNumber: 2_932_897) == nil)
    #expect(TaskDate(dayNumber: -719_163) == nil)
    #expect(date("9999-12-31").adding(days: 1) == nil)
    #expect(date("0001-01-01").adding(days: -1) == nil)
    #expect(date("2026-12-10").adding(days: Int.max) == nil)
    #expect(date("2026-12-10").adding(days: Int.min) == nil)
}

@Test func weekdays() {
    #expect(date("1970-01-01").weekday == .thu)
    #expect(date("2026-12-10").weekday == .thu)
    #expect(date("2026-12-07").weekday == .mon)
    #expect(date("2000-02-29").weekday == .tue)
    #expect(date("1969-12-28").weekday == .sun)
}

@Test func leapYears() {
    #expect(date("2024-02-28").adding(days: 1) == date("2024-02-29"))
    #expect(date("2026-02-28").adding(days: 1) == date("2026-03-01"))
    #expect(date("2000-02-28").adding(days: 2) == date("2000-03-01"))
    #expect(date("1900-02-28").adding(days: 1) == date("1900-03-01"))
    #expect(date("2100-02-28").adding(days: 1) == date("2100-03-01"))
    #expect(date("2024-12-31").adding(days: 1) == date("2025-01-01"))
}

@Test func addingMonthsClampsTheDay() {
    #expect(date("2026-01-31").adding(months: 1) == date("2026-02-28"))
    #expect(date("2028-01-31").adding(months: 1) == date("2028-02-29"))
    #expect(date("2026-03-31").adding(months: 1) == date("2026-04-30"))
    #expect(date("2026-12-31").adding(months: 2) == date("2027-02-28"))
    #expect(date("2026-03-31").adding(months: -1) == date("2026-02-28"))
    #expect(date("2026-01-15").adding(months: -1) == date("2025-12-15"))
    #expect(date("2024-02-29").adding(months: 12) == date("2025-02-28"))
    #expect(date("2024-02-29").adding(months: 48) == date("2028-02-29"))
    #expect(date("9999-12-01").adding(months: 1) == nil)
    #expect(date("0001-01-01").adding(months: -1) == nil)
    #expect(date("2026-01-01").adding(months: Int.max) == nil)
    #expect(date("2026-01-01").adding(months: Int.min) == nil)
}

// MARK: Next occurrence

@Test func intervalsFromOriginalDue() {
    #expect(next(.interval(count: 1, unit: .day), after: "2026-12-10", floor: "2026-12-10") == "2026-12-11")
    #expect(next(.interval(count: 3, unit: .day), after: "2026-12-30", floor: "2026-12-30") == "2027-01-02")
    #expect(next(.interval(count: 2, unit: .week), after: "2026-12-10", floor: "2026-12-10") == "2026-12-24")
    #expect(next(.interval(count: 1, unit: .month), after: "2026-12-10", floor: "2026-12-10") == "2027-01-10")
    #expect(next(.interval(count: 1, unit: .year), after: "2026-12-10", floor: "2026-12-10") == "2027-12-10")
    // completed early: still counted from the original due date
    #expect(next(.interval(count: 1, unit: .week), after: "2026-12-20", floor: "2026-12-10") == "2026-12-27")
}

@Test func lateTasksJumpToTheFirstOccurrenceNotBeforeToday() {
    // 1 Nov + 7k: 8, 15, 22, 29 Nov, 6, 13 Dec
    #expect(next(.interval(count: 1, unit: .week), after: "2026-11-01", floor: "2026-12-10") == "2026-12-13")
    // today itself is a valid occurrence
    #expect(next(.interval(count: 1, unit: .week), after: "2026-12-03", floor: "2026-12-10") == "2026-12-10")
    #expect(next(.interval(count: 1, unit: .day), after: "2020-01-01", floor: "2026-12-10") == "2026-12-10")
    #expect(next(.interval(count: 1, unit: .month), after: "2025-01-10", floor: "2026-12-10") == "2026-12-10")
    #expect(next(.interval(count: 1, unit: .month), after: "2025-01-10", floor: "2026-12-11") == "2027-01-10")
    #expect(next(.interval(count: 3, unit: .month), after: "2025-01-31", floor: "2026-12-10") == "2027-01-31")
    #expect(next(.interval(count: 1, unit: .year), after: "2020-06-01", floor: "2026-12-10") == "2027-06-01")
}

@Test func monthEndsAreNotLostOverSkippedMonths() {
    #expect(next(.interval(count: 1, unit: .month), after: "2026-01-31", floor: "2026-01-31") == "2026-02-28")
    #expect(next(.interval(count: 1, unit: .month), after: "2028-01-31", floor: "2028-01-31") == "2028-02-29")
    // counted from the original day every time, so March is the 31st again
    #expect(next(.interval(count: 1, unit: .month), after: "2026-01-31", floor: "2026-03-01") == "2026-03-31")
    #expect(next(.interval(count: 1, unit: .month), after: "2026-01-31", floor: "2026-04-01") == "2026-04-30")
    #expect(next(.interval(count: 1, unit: .month), after: "2026-08-31", floor: "2026-08-31") == "2026-09-30")
    #expect(next(.interval(count: 1, unit: .month), after: "2026-12-31", floor: "2026-12-31") == "2027-01-31")
}

@Test func leapDayYearly() {
    #expect(next(.interval(count: 1, unit: .year), after: "2024-02-29", floor: "2024-02-29") == "2025-02-28")
    #expect(next(.interval(count: 4, unit: .year), after: "2024-02-29", floor: "2024-02-29") == "2028-02-29")
    #expect(next(.interval(count: 1, unit: .year), after: "2024-02-29", floor: "2028-03-01") == "2029-02-28")
    #expect(next(.interval(count: 1, unit: .year), after: "2024-02-29", floor: "2028-02-29") == "2028-02-29")
    #expect(next(.interval(count: 1, unit: .year), after: "2023-02-28", floor: "2023-02-28") == "2024-02-28")
}

@Test func weekdayRecurrence() {
    let monThu = TaskRecurrence.weekdays([.mon, .thu])
    #expect(next(monThu, after: "2026-12-07", floor: "2026-12-07") == "2026-12-10")  // Mon -> Thu
    #expect(next(monThu, after: "2026-12-10", floor: "2026-12-10") == "2026-12-14")  // Thu -> Mon
    #expect(next(monThu, after: "2026-12-07", floor: "2026-12-11") == "2026-12-14")  // late: Fri -> Mon
    #expect(next(monThu, after: "2026-12-07", floor: "2026-12-14") == "2026-12-14")  // today counts
    #expect(next(.weekdays([.mon]), after: "2026-12-07", floor: "2026-12-07") == "2026-12-14")
    #expect(next(.weekdays([.sun, .sun]), after: "2026-12-10", floor: "2026-12-10") == "2026-12-13")
    #expect(next(.weekdays([]), after: "2026-12-10", floor: "2026-12-10") == nil)
}

@Test func invalidRecurrenceAndRangeLimits() {
    #expect(next(.interval(count: 0, unit: .day), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: -1, unit: .month), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: Int.max, unit: .week), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: Int.max, unit: .year), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: 1, unit: .day), after: "9999-12-31", floor: "9999-12-31") == nil)
    #expect(next(.interval(count: 1, unit: .year), after: "9999-06-01", floor: "9999-06-01") == nil)
    #expect(next(.weekdays([.mon]), after: "9999-12-31", floor: "9999-12-31") == nil)
}

// MARK: Completing a recurring task in the text of a note

@Test func completesWeeklyTask() {
    let note = "# Kolo\n- [ ] Promazat řetěz @2026-12-03 09:30 every week !! #kolo\nkonec\n"
    let result = complete(note, line: 1)
    #expect(
        result?.text
            == "# Kolo\n- [ ] Promazat řetěz @2026-12-10 09:30 every week !! #kolo\n"
            + "- [x] Promazat řetěz @2026-12-03 09:30 every week !! #kolo done:2026-12-10\nkonec\n")
    #expect(result?.openLine == 1)
    #expect(result?.completedLine == 2)
    #expect(result?.nextDue == TaskDue(date: date("2026-12-10"), time: TaskTime(hour: 9, minute: 30)))
}

@Test func completingKeepsTheSeriesAnchoredAtTheOriginalDue() {
    let result = complete("- [ ] a @2026-12-20 every week\n")
    #expect(result?.text == "- [ ] a @2026-12-27 every week\n- [x] a @2026-12-20 every week done:2026-12-10\n")
    // behind schedule: jumps to the first occurrence from today on
    let late = complete("- [ ] a @2026-11-01 every week\n")
    #expect(late?.text == "- [ ] a @2026-12-13 every week\n- [x] a @2026-11-01 every week done:2026-12-10\n")
}

@Test func taskWithoutDueGetsOneFromTheCompletionDate() {
    #expect(
        complete("- [ ] a every 2 weeks\n")?.text
            == "- [ ] a every 2 weeks @2026-12-24\n- [x] a every 2 weeks done:2026-12-10\n")
    #expect(complete("- [ ] a every day\n")?.nextDue == TaskDue(date: date("2026-12-11")))
    #expect(complete("- [ ] a every mon\n")?.nextDue == TaskDue(date: date("2026-12-14")))
    #expect(complete("- [ ] a every month\n", today: "2026-01-31")?.nextDue == TaskDue(date: date("2026-02-28")))
}

@Test func keepsLineEndingsIndentationBulletAndQuote() {
    let crlf = "a\r\n  * [@] b @2026-12-10 every day ^id\r\nz\r\n"
    #expect(
        complete(crlf, line: 1)?.text
            == "a\r\n  * [ ] b @2026-12-11 every day\r\n  * [x] b @2026-12-10 every day done:2026-12-10 ^id\r\nz\r\n")
    #expect(
        complete("> - [ ] q @2026-12-09 every day\n", today: "2026-12-10")?.text
            == "> - [ ] q @2026-12-10 every day\n> - [x] q @2026-12-09 every day done:2026-12-10\n")
    #expect(
        complete("3. [ ] n @2026-12-10 every year\r")?.text
            == "3. [ ] n @2027-12-10 every year\r3. [x] n @2026-12-10 every year done:2026-12-10\r")
}

@Test func lastLineWithoutEndingGetsOne() {
    #expect(
        complete("- [ ] a @2026-12-10 every day")?.text
            == "- [ ] a @2026-12-11 every day\n- [x] a @2026-12-10 every day done:2026-12-10")
    #expect(
        complete("x\r\n- [ ] a @2026-12-10 every day", line: 1)?.text
            == "x\r\n- [ ] a @2026-12-11 every day\r\n- [x] a @2026-12-10 every day done:2026-12-10")
}

@Test func subtasksAndAttachedTextStayUnderTheCompletedLine() {
    let note = "- [ ] a @2026-12-10 every week\n    - [ ] sub\n    - [x] sub 2\n\n    text\n- [ ] other\n"
    #expect(
        complete(note)?.text
            == "- [ ] a @2026-12-17 every week\n- [x] a @2026-12-10 every week done:2026-12-10\n"
            + "    - [ ] sub\n    - [x] sub 2\n\n    text\n- [ ] other\n")
    // a subtask can recur on its own
    #expect(
        complete(note, line: 1) == nil)
    #expect(complete("- [ ] p\n    - [ ] s @2026-12-10 every day\n", line: 1)?.openLine == 1)
}

@Test func blockIDStaysWithTheCompletedLine() {
    #expect(
        complete("- [ ] a @2026-12-10 every day ^abc-1\n")?.text
            == "- [ ] a @2026-12-11 every day\n- [x] a @2026-12-10 every day done:2026-12-10 ^abc-1\n")
}

@Test func multilineCommentOpenerStaysWithTheCompletedLine() {
    let note = "- [ ] a @2026-12-10 every day %% hidden\n- [ ] hidden task\n%%\n- [ ] visible\n"
    let result = complete(note)
    #expect(
        result?.text
            == "- [ ] a @2026-12-11 every day\n- [x] a @2026-12-10 every day done:2026-12-10 %% hidden\n"
            + "- [ ] hidden task\n%%\n- [ ] visible\n")
    // the same tasks are visible as before, plus the new occurrence
    #expect(TaskItem.parseAll(in: result?.text ?? "").map(\.text).count == 3)
    #expect(TaskItem.parseAll(in: note).map(\.text).count == 2)
    // a comment closed on the same line is ordinary text and is copied
    #expect(
        complete("- [ ] a @2026-12-10 every day %% c %%\n")?.text
            == "- [ ] a @2026-12-11 every day %% c %%\n- [x] a @2026-12-10 every day %% c %% done:2026-12-10\n")
}

@Test func staleDoneTokenIsReplacedAndDroppedFromTheCopy() {
    let result = complete("- [ ] a @2026-12-10 every day done:2020-01-01\n")
    #expect(result?.text == "- [ ] a @2026-12-11 every day\n- [x] a @2026-12-10 every day done:2026-12-10\n")
}

@Test func firstOccurrenceWins() {
    // the second due date and the second recurrence are plain text and stay as they are
    let result = complete("- [ ] a @2026-12-10 @2027-01-01 every day every week\n")
    #expect(
        result?.text
            == "- [ ] a @2026-12-11 @2027-01-01 every day every week\n"
            + "- [x] a @2026-12-10 @2027-01-01 every day every week done:2026-12-10\n")
}

@Test func timeOfTheDueIsKeptAsWritten() {
    // 02:30 does not exist on 29 March 2026 in Prague (clocks jump from 02:00 to 03:00); it is a wall-clock
    // value without a zone, so it is neither moved nor rejected
    let result = complete("- [ ] a @2026-03-28 02:30 every day\n", today: "2026-03-28")
    #expect(result?.nextDue == TaskDue(date: date("2026-03-29"), time: TaskTime(hour: 2, minute: 30)))
    #expect(result?.text.hasPrefix("- [ ] a @2026-03-29 02:30 every day\n") == true)
    // `9:30` is written back as `09:30` on the new line only; the completed line is untouched
    let short = complete("- [ ] a @2026-12-10 9:30 every day\n")
    #expect(short?.text == "- [ ] a @2026-12-11 09:30 every day\n- [x] a @2026-12-10 9:30 every day done:2026-12-10\n")
}

@Test func refusesWhatIsNotACompletableRecurringTask() {
    let task = "- [ ] a @2026-12-10 every day\n"
    #expect(complete(task, line: -1) == nil)
    #expect(complete(task, line: 1) == nil)
    #expect(complete(task, line: Int.max) == nil)
    #expect(complete(task, line: Int.min) == nil)
    #expect(complete("", line: 0) == nil)
    #expect(complete("- [ ] a @2026-12-10\n") == nil)  // no recurrence
    #expect(complete("- [x] a @2026-12-10 every day\n") == nil)  // already done
    #expect(complete("- [-] a @2026-12-10 every day\n") == nil)  // cancelled
    #expect(complete("plain every day\n") == nil)
    #expect(complete("```\n- [ ] a every day\n```\n", line: 1) == nil)
    #expect(complete("    - [ ] a every day\n") == nil)
    #expect(complete("%% - [ ] a every day %%\n") == nil)
    #expect(complete("- [ ] a @9999-12-31 every day\n") == nil)  // out of range
}

@Test func completionIsStableWhenRepeated() {
    // the new open line can be completed again; the history lines pile up under it
    let first = complete("- [ ] a @2026-12-10 every day\n")
    let second = first.flatMap { complete($0.text, today: "2026-12-11") }
    #expect(
        second?.text
            == "- [ ] a @2026-12-12 every day\n- [x] a @2026-12-11 every day done:2026-12-11\n"
            + "- [x] a @2026-12-10 every day done:2026-12-10\n")
}

// MARK: Today and the time zone

@Test func todayDependsOnlyOnTheGivenTimeZone() {
    let moment = instant("2026-12-10T23:30:00Z")
    #expect(TaskViewContext(now: moment, timeZone: TimeZone(secondsFromGMT: 0)!)?.today == date("2026-12-10"))
    #expect(TaskViewContext(now: moment, timeZone: TimeZone(secondsFromGMT: 3600)!)?.today == date("2026-12-11"))
    #expect(TaskViewContext(now: moment, timeZone: TimeZone(secondsFromGMT: -8 * 3600)!)?.today == date("2026-12-10"))
    #expect(TaskViewContext(now: moment, timeZone: TimeZone(secondsFromGMT: 13 * 3600)!)?.today == date("2026-12-11"))
    // the same note, completed at the same instant in two zones
    let note = "- [ ] a @2026-12-09 every day\n"
    for (zone, expected) in [(0, "2026-12-10"), (2 * 3600, "2026-12-11")] {
        let today = TaskViewContext(now: moment, timeZone: TimeZone(secondsFromGMT: zone)!)!.today
        #expect(TaskItem.completeRecurring(in: note, line: 0, today: today)?.nextDue.date == date(expected))
    }
}

@Test func todayAcrossDaylightSavingChanges() throws {
    let prague = try #require(TimeZone(identifier: "Europe/Prague"))
    // 29 March 2026: 02:00 CET -> 03:00 CEST (01:00 UTC); local midnight is 23:00 UTC on the 28th
    #expect(TaskViewContext(now: instant("2026-03-28T22:59:59Z"), timeZone: prague)?.today == date("2026-03-28"))
    #expect(TaskViewContext(now: instant("2026-03-28T23:00:00Z"), timeZone: prague)?.today == date("2026-03-29"))
    #expect(TaskViewContext(now: instant("2026-03-29T00:59:59Z"), timeZone: prague)?.today == date("2026-03-29"))
    #expect(TaskViewContext(now: instant("2026-03-29T01:00:00Z"), timeZone: prague)?.today == date("2026-03-29"))
    #expect(TaskViewContext(now: instant("2026-03-29T21:59:59Z"), timeZone: prague)?.today == date("2026-03-29"))
    #expect(TaskViewContext(now: instant("2026-03-29T22:00:00Z"), timeZone: prague)?.today == date("2026-03-30"))
    // 25 October 2026: 03:00 CEST -> 02:00 CET, the hour 02:00-03:00 happens twice (00:00 and 01:00 UTC)
    #expect(TaskViewContext(now: instant("2026-10-24T22:00:00Z"), timeZone: prague)?.today == date("2026-10-25"))
    #expect(TaskViewContext(now: instant("2026-10-25T00:30:00Z"), timeZone: prague)?.today == date("2026-10-25"))
    #expect(TaskViewContext(now: instant("2026-10-25T01:30:00Z"), timeZone: prague)?.today == date("2026-10-25"))
    #expect(TaskViewContext(now: instant("2026-10-25T22:59:59Z"), timeZone: prague)?.today == date("2026-10-25"))
    #expect(TaskViewContext(now: instant("2026-10-25T23:00:00Z"), timeZone: prague)?.today == date("2026-10-26"))

    let newYork = try #require(TimeZone(identifier: "America/New_York"))
    #expect(TaskViewContext(now: instant("2026-11-01T05:30:00Z"), timeZone: newYork)?.today == date("2026-11-01"))
    #expect(TaskViewContext(now: instant("2026-11-01T06:30:00Z"), timeZone: newYork)?.today == date("2026-11-01"))
    #expect(TaskViewContext(now: instant("2026-11-01T03:59:59Z"), timeZone: newYork)?.today == date("2026-10-31"))
    #expect(TaskViewContext(now: instant("2026-03-08T04:59:59Z"), timeZone: newYork)?.today == date("2026-03-07"))
    #expect(TaskViewContext(now: instant("2026-03-08T05:00:00Z"), timeZone: newYork)?.today == date("2026-03-08"))
}

@Test func unmatchedCommentDelimiterDoesNotHideTheCompletedLine() {
    let result = complete("- [ ] a @2026-12-10 every day %% unfinished\n- [ ] b\n")
    #expect(
        result?.text
            == "- [ ] a @2026-12-11 every day unfinished\n- [x] a @2026-12-10 every day %% unfinished done:2026-12-10\n- [ ] b\n"
    )
    #expect(TaskItem.parseAll(in: result?.text ?? "").count == 3)
}

/// Random notes with comment delimiters, code fences and inline code around a recurring task: completing it never
/// changes what the rest of the note hides.
@Test func completionKeepsStructureForRandomNotes() {
    var generator = SplitMix(seed: 42)
    let pieces = ["%%", "`", "```", "~~~", "%% x", "x %%", "- [ ] t", "text", "", "    code", "> ", "- ", "``"]
    let recurring = [
        "- [ ] r @2026-12-10 every day", "- [ ] r every week %%", "- [@] r %% c @2026-12-01 every day ^id",
        "> - [ ] r `a %% every day", "- [ ] r every day %% %% %%", "  - [ ] r every day `%%`", "- [ ] r every day ```",
    ]
    var completed = 0
    for _ in 0..<3000 {
        func random(_ count: Int) -> String {
            (0..<count).map { _ in pieces[Int(generator.next() % UInt64(pieces.count))] }.joined(separator: " ")
        }
        var lines = (0..<Int(generator.next() % 4)).map { _ in random(Int(generator.next() % 3)) }
        let index = lines.count
        lines.append(recurring[Int(generator.next() % UInt64(recurring.count))])
        lines.append(contentsOf: (0..<Int(generator.next() % 4)).map { _ in random(Int(generator.next() % 3)) })
        let note = lines.joined(separator: "\n") + "\n"
        let before = TaskItem.parseAll(in: note)
        guard before.contains(where: { $0.lineNumber == index }),
            let result = complete(note, line: index)
        else { continue }
        completed += 1
        let after = TaskItem.parseAll(in: result.text)
        #expect(after.count == before.count + 1, "\(note.debugDescription)")
        let sources = Dictionary(uniqueKeysWithValues: after.map { ($0.lineNumber, $0) })
        #expect(sources[index]?.state == .open && sources[index + 1]?.state == .done, "\(note.debugDescription)")
        #expect(
            sources[index]?.recurrence == before.first { $0.lineNumber == index }?.recurrence,
            "\(note.debugDescription)")
        #expect(sources[index]?.due != nil, "\(note.debugDescription)")
        for task in before where task.lineNumber != index {
            let moved = task.lineNumber < index ? task.lineNumber : task.lineNumber + 1
            #expect(sources[moved]?.source == task.source, "\(note.debugDescription)")
        }
    }
    #expect(completed > 500)
}

private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Test func unmatchedDelimiterFallbackKeepsTokensAfterIt() {
    let result = complete("- [ ] a %% unfinished @2026-12-10 every day\n")
    #expect(result?.nextDue == TaskDue(date: date("2026-12-11")))
    #expect(
        result?.text
            == "- [ ] a unfinished @2026-12-11 every day\n- [x] a %% unfinished @2026-12-10 every day done:2026-12-10\n"
    )
    let tasks = TaskItem.parseAll(in: result?.text ?? "")
    #expect(tasks.count == 2)
    #expect(tasks[0].recurrence == .interval(count: 1, unit: .day))
}

// MARK: Extreme values

private let extremes = [Int.min, Int.min + 1, -4_000_000, -1, 0, 1, 7, 12, 9999, 4_000_000, Int.max - 1, Int.max]

@Test func publicArithmeticNeverTrapsOnExtremeValues() {
    let dates = ["0001-01-01", "0001-02-28", "1970-01-01", "2024-02-29", "9999-12-31"].map(date)
    for base in dates {
        for value in extremes {
            if let byDays = base.adding(days: value) {
                #expect(base.days(to: byDays) == value)
            }
            if let byMonths = base.adding(months: value) {
                #expect((byMonths.year * 12 + byMonths.month) - (base.year * 12 + base.month) == value)
            }
            for unit in TaskRecurrence.Unit.allCases {
                for floor in dates {
                    let recurrence = TaskRecurrence.interval(count: value, unit: unit)
                    if let next = recurrence.nextOccurrence(after: base, notBefore: floor) {
                        #expect(value >= 1 && next > base && next >= floor)
                    }
                }
            }
        }
        for floor in dates {
            for days in [[], [TaskWeekday.mon], TaskWeekday.allCases] {
                if let next = TaskRecurrence.weekdays(days).nextOccurrence(after: base, notBefore: floor) {
                    #expect(next > base && next >= floor && days.contains(next.weekday))
                }
            }
        }
    }
    for value in extremes {
        #expect(TaskDate(dayNumber: value) == nil || (-719_162...2_932_896).contains(value))
        #expect(TaskDate(year: value, month: 1, day: 1) == nil || (1...9999).contains(value))
        #expect(TaskDate(year: 2026, month: value, day: 1) == nil || (1...12).contains(value))
        #expect(TaskDate(year: 2026, month: 1, day: value) == nil || (1...31).contains(value))
        #expect(TaskDate.daysInMonth(year: value, month: 2) >= 28)
    }
}

@Test func extremeCountsAndDistancesGiveNilOrAValidDate() {
    #expect(next(.interval(count: Int.max, unit: .day), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: Int.max / 7, unit: .week), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: Int.max / 7 + 1, unit: .week), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: Int.max / 12 + 1, unit: .year), after: "2026-12-10", floor: "2026-12-10") == nil)
    #expect(next(.interval(count: Int.max, unit: .month), after: "0001-01-01", floor: "9999-12-31") == nil)
    #expect(next(.interval(count: 1, unit: .day), after: "0001-01-01", floor: "9999-12-31") == "9999-12-31")
    #expect(next(.interval(count: Int.max, unit: .day), after: "0001-01-01", floor: "9999-12-31") == nil)
    #expect(date("9999-12-30").adding(days: 1) == date("9999-12-31"))
    #expect(date("9999-12-30").adding(days: 2) == nil)
    #expect(date("0001-01-01").days(to: date("9999-12-31")) == 3_652_058)
    #expect(date("9999-12-31").days(to: date("0001-01-01")) == -3_652_058)
}
