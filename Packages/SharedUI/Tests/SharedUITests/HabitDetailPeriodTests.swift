import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// The boxes of weeks and months and the texts beside them (#1435).
@Suite struct HabitDetailPeriodTests {
    private let english = Locale(identifier: "en_US")

    private func day(_ text: String) throws -> TaskDate { try #require(TaskDate(text)) }

    private func habit(_ goal: String, _ days: [String], today: String) throws -> Habit {
        let record = days.map { "- \($0)\n" }.joined()
        return try #require(
            Habit(path: "A.md", text: "---\nhabit: \(goal)\n---\n## !record\n" + record, today: try day(today)))
    }

    @Test func theFiguresHaveTheBoxesOfTheGoal() throws {
        func figures(_ goal: String) throws -> HabitDetailFigures {
            HabitDetailFigures(
                HabitDetailRequest(
                    goal: HabitGoal(goal), days: [], today: try day("2026-12-24"), month: try day("2026-12-01")))
        }
        #expect(try figures("3x week").periods.count == 52)
        #expect(try figures("10x month").periods.count == 24)
        #expect(try figures("every day").periods.isEmpty)
        #expect(try figures("every day").weeks.count == 12)
    }

    @Test func aMetWeekOrMonthSaysHowOftenInsteadOfTheCount() throws {
        let week = try habit("every week", ["2026-12-22", "2026-12-23"], today: "2026-12-24")
        #expect(HabitDetailText.summary(week, locale: english) == "1× a week. Done, 2× this week.")
        let month = try habit("2x month", ["2026-12-02", "2026-12-03", "2026-12-04"], today: "2026-12-24")
        #expect(HabitDetailText.summary(month, locale: english) == "2× a month. Done, 3× this month.")
        let open = try habit("3x week", ["2026-12-22"], today: "2026-12-24")
        #expect(HabitDetailText.summary(open, locale: english).hasPrefix("3× a week, now 1 of 3. "))
    }

    @Test(arguments: ["every day", "3x week", "10x month"])
    func metShowsADashUntilAPeriodIsFinished(goal: String) throws {
        let today = try day("2026-12-24")
        let none = HabitStatistics(goal: HabitGoal(goal), days: [today], today: today)
        #expect(HabitDetailText.statistics(none)[1].value == "–")
        let some = HabitStatistics(goal: HabitGoal(goal), days: [try day("2026-10-01")], today: today)
        #expect(HabitDetailText.statistics(some)[1].value.contains(" of "))
    }

    @Test func aBoxSaysItsRangeAndHowOftenItWasDone() throws {
        let boxes = HabitOverviewPeriod.last(
            goal: .perWeek(3), days: [try day("2026-12-29"), try day("2027-01-02")], today: try day("2027-01-02"))
        let last = try #require(boxes.last)
        #expect(HabitDetailText.period(last, unit: .weeks, locale: english) == "Dec 28 – Jan 3, 2027: done 2×")
        #expect(
            HabitDetailText.spokenPeriod(last, unit: .weeks, locale: english)
                == "Dec 28 – Jan 3, 2027, this week, partly met, done 2×")
        let before = try #require(boxes.first)
        #expect(HabitDetailText.period(before, unit: .weeks, locale: english).hasSuffix(": before the start"))
        let months = HabitOverviewPeriod.last(
            goal: .perMonth(1), days: [try day("2026-12-05")], today: try day("2027-01-02"))
        let december = months[months.count - 2]
        #expect(HabitDetailText.period(december, unit: .months, locale: english) == "December 2026: done 1×")
        #expect(
            HabitDetailText.spokenPeriod(december, unit: .months, locale: english)
                == "December 2026, met, done 1×")
    }
}
