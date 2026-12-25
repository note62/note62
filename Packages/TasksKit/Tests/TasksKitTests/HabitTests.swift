import Foundation
import Testing

@testable import TasksKit

private func day(_ text: String) -> TaskDate { TaskDate(text)! }

private func days(_ texts: String...) -> Set<TaskDate> { Set(texts.map(day)) }

@Suite struct HabitGoalTests {
    @Test func readsTheGoals() {
        #expect(HabitGoal("every day") == .daily)
        #expect(HabitGoal("Every  Fri,mon,wed") == .weekdays([.mon, .wed, .fri]))
        #expect(HabitGoal("every weekday") == .weekdays([.mon, .tue, .wed, .thu, .fri]))
        #expect(HabitGoal("every week") == .perWeek(1))
        #expect(HabitGoal("3x week") == .perWeek(3))
        #expect(HabitGoal("10x month") == .perMonth(10))
    }

    @Test(arguments: [
        "", "sometimes", "every 2 days", "every month", "every day after done", "every week 3x",
        "every day please", "0x week", "8x week", "32x month", "+3x week", "3x year",
    ])
    func keepsWhatItCannotRead(_ text: String) {
        #expect(HabitGoal(text) == .unreadable(text))
    }

    @Test func takesTheKeyOfTheFrontmatter() {
        for key in ["\"habit\"", "'habit'", "habit "] {
            #expect(HabitGoal.of(note: "---\n\(key): every day\n---\n") == .daily)
        }
        #expect(HabitGoal.of(note: "---\n\"habits\": every day\n---\n") == nil)
        #expect(HabitGoal.of(note: "---\nhabit: 3x week\n---\ntext") == .perWeek(3))
        #expect(HabitGoal.of(note: "\u{FEFF}---\r\nhabit: \"every day\" # soon\r\n---\r\n") == .daily)
        #expect(HabitGoal.of(note: "---\nhabit: every day # daily\n---\n") == .daily)
        #expect(HabitGoal.of(note: "---\nhabit:\n  - a\n---\n") == .unreadable(""))
        #expect(HabitGoal.of(note: "---\ntitle: x\n  habit: every day\n---\n") == nil)
        #expect(HabitGoal.of(note: "habit: every day\n") == nil)
    }
}

@Suite struct HabitRecordTests {
    @Test func readsTolerantly() {
        let note = """
            ---
            habit: every day
            ---
            - 2026-01-01 above the heading
            ## !Record ##
            - 2026-12-22 bike, 40 min
              - 2026-01-02 nested
            * 2026-12-18
            + 2026-12-18, again
            - [x] 2026-01-03
            - 2026-02-30
            - 2026-01-04T10:00
            text 2026-01-05
            ```
            - 2026-01-06
            ```
            <!--
            - 2026-01-07
            -->
            ### 2025
            - 2025-12-31
            ## Record
            - 2026-01-08
            """
        let record = HabitRecord(note: note)
        #expect(record.days == days("2026-12-22", "2026-12-18", "2025-12-31"))
        #expect(record.entries.first?.note == "bike, 40 min")
        #expect(record.entries.count == 4)
        let setext = "  !RECORD  \n------\n- 2026-12-01\n\nNext\n====\n- 2026-12-02\n"
        #expect(HabitRecord(note: setext).days == days("2026-12-01"))
    }

    @Test func checkingKeepsTheDirectionAndEveryOtherByte() {
        let note = "x\r\n## !record\r\n- 2026-12-22 bike\r\n  more\r\n- 2026-12-16\r\nkeep  \r\n"
        let added = HabitRecord.checking(day("2026-12-18"), comment: "a\nb", in: note)
        #expect(added == note.replacingOccurrences(of: "- 2026-12-16", with: "- 2026-12-18 a b\r\n- 2026-12-16"))
        #expect(HabitRecord.checking(day("2026-12-16"), in: note) == note)
        #expect(HabitRecord.unchecking(day("2026-12-18"), in: added ?? "") == note)
        let ascending = "## !record\n* 2026-12-01\n* 2026-12-05"
        #expect(
            HabitRecord.checking(day("2026-12-09"), in: ascending)
                == ascending + "\n* 2026-12-09")
        #expect(
            HabitRecord.unchecking(day("2026-12-05"), in: ascending) == "## !record\n* 2026-12-01")
        #expect(HabitRecord.unchecking(day("2026-12-24"), in: ascending) == ascending)
    }

    @Test(arguments: [
        ("", "## !record\n- 2026-12-20\n"),
        ("Text", "Text\n\n## !record\n- 2026-12-20"),
        ("---\nhabit: every day\n---\n", "---\nhabit: every day\n---\n\n## !record\n- 2026-12-20\n"),
        ("## !record\n", "## !record\n- 2026-12-20\n"),
        ("## !record", "## !record\n- 2026-12-20"),
        ("## !record\n\nWhy.\n", "## !record\n\n- 2026-12-20\n\nWhy.\n"),
    ])
    func checksWhereThereIsNoList(_ note: String, _ expected: String) {
        #expect(HabitRecord.checking(day("2026-12-20"), in: note) == expected)
    }

    @Test func doesNotWriteWhereItWouldNotBeRead() {
        #expect(HabitRecord.checking(day("2026-12-20"), in: "```\nopen") == nil)
    }

    @Test func skipsNestedItemsBeforeTheFirstDay() {
        let note = "## !record\n- background\n  - 2026-12-22 nested\n"
        #expect(HabitRecord(note: note).days.isEmpty)
        #expect(HabitRecord.unchecking(day("2026-12-22"), in: note) == note)
    }

    @Test func skipsCommentsThatStartInsideALine() {
        let note = "## !record\nText %% hidden\n- 2026-12-22\n%%\n- 2026-12-21 `%%` kept\n- 2026-12-20\n"
        #expect(HabitRecord(note: note).days == days("2026-12-21", "2026-12-20"))
        // A `%%` that is never closed is plain text, as for tasks.
        #expect(HabitRecord(note: "## !record\n100 %%\n- 2026-12-19\n").days == days("2026-12-19"))
    }

    @Test func takesTheWholeSetextHeading() {
        #expect(HabitRecord(note: "Notes\n!record\n---\n- 2026-12-22\n").days.isEmpty)
        #expect(HabitRecord(note: "- a\nfoo\n!record\n---\n- 2026-12-22\n").days.isEmpty)
    }

    @Test func addsBelowWhatIsNestedAfterABlankLine() {
        let note = "## !record\n- 2026-12-22\n\n  bike, 40 min\n"
        let list = "## !record\n- 2026-12-22\n- 2026-12-23\n\n  bike\n"
        #expect(HabitRecord.checking(day("2026-12-20"), in: note) == note + "- 2026-12-20\n")
        #expect(HabitRecord.checking(day("2026-12-24"), in: list) == list + "- 2026-12-24\n")
    }

    @Test func skipsDisplayMath() {
        let note = "## !record\n\n$$\n- 2026-12-22\n$$\n"
        #expect(HabitRecord(note: note).days.isEmpty)
        #expect(HabitRecord.unchecking(day("2026-12-22"), in: note) == note)
    }

    @Test func readsLikeTheAppShowsTheNote() {
        #expect(HabitRecord(note: "## !record\n-     2026-12-22\n-\t\t2026-12-23\n").days.isEmpty)
        #expect(HabitRecord(note: "## !record\t##\n- 2026-12-22\n").days == days("2026-12-22"))
    }

    /// An edit that would change which other days count is refused.
    @Test func refusesWhatWouldChangeOtherDays() {
        let indented = "## !record\n  Other\n===\n- 2026-12-12\n"
        #expect(HabitRecord.checking(day("2026-12-20"), in: indented) == nil)
        // Without the item the text above the rule would be a heading that ends the record.
        let heading = "## !record\ntext\n- 2026-12-22\n---\n- 2026-12-21\n"
        #expect(HabitRecord(note: heading).days == days("2026-12-22", "2026-12-21"))
        #expect(HabitRecord.unchecking(day("2026-12-22"), in: heading) == nil)
    }

    @Test func addsToTheFirstRecordOnly() {
        let note = "## !record\n- 2026-12-10\n## !record\n- 2026-12-05\n- 2026-12-01\n"
        #expect(
            HabitRecord.checking(day("2026-12-03"), in: note)
                == note.replacingOccurrences(of: "- 2026-12-10\n", with: "- 2026-12-10\n- 2026-12-03\n"))
    }

    @Test func onlyTheRecordHeadingCounts() {
        #expect(HabitRecord(note: "- 2026-12-01\n## Record\n- 2026-12-02\n").days.isEmpty)
        let two = "# !record\n- 2026-12-05\n# Other\n- 2026-12-06\n### !record\n- 2026-12-01\n"
        #expect(HabitRecord(note: two).days == days("2026-12-05", "2026-12-01"))
        #expect(
            HabitRecord.checking(day("2026-12-09"), in: two)
                == two.replacingOccurrences(of: "- 2026-12-05", with: "- 2026-12-09\n- 2026-12-05"))
    }
}

private struct Habit {
    let name: String
    let goal: HabitGoal
    let days: Set<TaskDate>

    init(_ name: String, _ goal: HabitGoal, _ days: Set<TaskDate>) {
        self.name = name
        self.goal = goal
        self.days = days
    }
}

@Suite struct HabitStatusTests {
    /// 2026-12-21 is a Monday.
    private func state(_ goal: HabitGoal, _ done: Set<TaskDate>, _ today: String) -> HabitState {
        HabitStatus(goal: goal, days: done, today: day(today)).state
    }

    @Test func statesOfAWeek() {
        let goal = HabitGoal.perWeek(3)
        #expect(state(goal, [], "2026-12-24") == .open)
        #expect(state(goal, [], "2026-12-25") == .urgent)
        #expect(state(goal, [], "2026-12-26") == .missed)
        #expect(state(goal, days("2026-12-21"), "2026-12-21") == .doneToday)
        #expect(state(goal, days("2026-12-21", "2026-12-22", "2026-12-23"), "2026-12-24") == .done)
        // Sunday of the week before and a day in the future do not count.
        let other = HabitStatus(goal: goal, days: days("2026-12-20", "2026-12-27"), today: day("2026-12-21"))
        #expect(other.progress == HabitProgress(done: 0, target: 3))
        #expect(state(.unreadable("x"), [], "2026-12-21") == .unreadableGoal)
    }

    @Test func daysAndMonths() {
        #expect(state(.daily, [], "2026-12-21") == .urgent)
        let chosen = HabitStatus(goal: .weekdays([.wed]), days: [], today: day("2026-12-21"))
        #expect(!chosen.isPlannedToday && chosen.progress == nil && chosen.state == .open)
        #expect(state(.perMonth(2), [], "2028-02-28") == .urgent)
        #expect(state(.perMonth(2), [], "2028-02-29") == .missed)
    }

    @Test func todayIsUrgentThenOpenThenMissed() {
        let habits = [
            Habit("open", .perMonth(1), []), Habit("missed", .perWeek(6), []), Habit("urgent", .daily, []),
            Habit("checked", .perWeek(3), days("2026-12-23")), Habit("met", .perWeek(1), days("2026-12-21")),
            Habit("rest", .weekdays([.mon]), []), Habit("unreadable", .unreadable(""), []), Habit("second", .daily, []),
        ]
        let shown = HabitStatus.today(habits) { HabitStatus(goal: $0.goal, days: $0.days, today: day("2026-12-23")) }
        #expect(shown.map(\.name) == ["urgent", "second", "open", "missed"])
    }

    /// The same instant is another day in another zone, and a day with a clock change stays one day.
    @Test func theDayFollowsTheZone() throws {
        let format = ISO8601DateFormatter()
        let prague = try #require(TimeZone(identifier: "Europe/Prague"))
        let late = try #require(format.date(from: "2027-03-27T23:30:00Z"))
        #expect(TaskDate(late, in: prague) == day("2027-03-28"))
        #expect(TaskDate(late, in: .gmt) == day("2027-03-27"))
        #expect(state(.perWeek(1), days("2027-03-22"), "2027-03-28") == .done)
    }
}

@Suite struct HabitStatisticsTests {
    @Test func weeksInARow() {
        // Weeks from Monday: 30 Nov (first, not met), 7 Dec met, 14 Dec missed, 21 Dec met, 28 Dec running.
        let done = days("2026-12-03", "2026-12-07", "2026-12-08", "2026-12-21", "2026-12-22", "2026-12-29")
        let now = HabitStatistics(goal: .perWeek(2), days: done, today: day("2026-12-30"))
        #expect((now.unit, now.inARow, now.met, now.finished, now.total) == (.weeks, 1, 2, 3, 6))
        let met = HabitStatistics(goal: .perWeek(1), days: done, today: day("2026-12-30"))
        #expect((met.inARow, met.met, met.finished) == (2, 3, 4))
        // Another goal, the same record.
        let daily = HabitStatistics(goal: .daily, days: done, today: day("2026-12-29"))
        #expect((daily.unit, daily.inARow, daily.total) == (.days, 1, 6))
    }

    @Test func chosenDaysAndMonths() {
        let goal = HabitGoal.weekdays([.mon, .fri])
        let record = days("2026-12-18", "2026-12-21", "2026-12-23")
        let chosen = HabitStatistics(goal: goal, days: record, today: day("2026-12-25"))
        #expect((chosen.inARow, chosen.met, chosen.finished, chosen.total) == (2, 2, 2, 3))
        let month = HabitStatistics(goal: .perMonth(1), days: days("2026-10-05"), today: day("2026-12-01"))
        #expect((month.unit, month.inARow, month.met, month.finished) == (.months, 0, 1, 2))
        let empty = HabitStatistics(goal: .daily, days: [], today: day("2026-12-01"))
        #expect((empty.inARow, empty.finished, empty.total) == (0, 0, 0))
    }

    @Test func twelveWeeks() {
        let record = days("2026-12-07", "2026-12-08", "2026-12-15", "2026-12-22")
        let weeks = HabitOverviewDay.weeks(goal: .perWeek(2), days: record, today: day("2026-12-23"))
        #expect(weeks.count == 12 && weeks.allSatisfy { $0.count == 7 })
        #expect(weeks[0][0].date == day("2026-10-05"))
        #expect(weeks[9].map(\.mark) == [.done, .done, .empty, .empty, .empty, .empty, .empty])
        #expect(weeks[10].map(\.mark) == [.missed, .done, .missed, .missed, .missed, .missed, .missed])
        #expect(weeks[11].map(\.mark) == [.empty, .done, .empty, .future, .future, .future, .future])
        // Nothing is missed before the first record.
        #expect(weeks[8].allSatisfy { $0.mark == .empty })
    }
}
