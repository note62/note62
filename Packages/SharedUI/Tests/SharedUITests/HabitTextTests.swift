import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// The mark and the texts of a habit in the list and in Today (#1052).
@MainActor
@Suite struct HabitTextTests {
    /// Friday, 25 December 2026.
    private let today = TaskDate(year: 2026, month: 12, day: 25)

    private func habit(_ goal: String, _ days: [Int] = []) throws -> Habit {
        let record = days.map { "- 2026-12-\($0)\n" }.joined()
        let text = "---\nhabit: \(goal)\n---\n## !record\n\(record)"
        let day = try #require(today)
        return try #require(Habit(path: "Habits/Read.md", text: text, today: day))
    }

    private func mark(_ goal: String, _ days: [Int] = []) throws -> HabitMark {
        HabitMark(try habit(goal, days).status)
    }

    @Test func everyStateHasItsMark() throws {
        #expect(try mark("every day", [25]) == .done)
        #expect(try mark("3x week", [25]) == .doneToday)
        #expect(try mark("2x week") == .open)
        #expect(try mark("every day") == .urgent)
        #expect(try mark("5x week", [21]) == .missed)
        #expect(try mark("often") == .open)
        #expect(try mark("often", [25]) == .doneToday)
    }

    @Test func theListSaysHowFarAHabitIs() throws {
        #expect(HabitText.progress(try habit("every day")) == "today")
        #expect(HabitText.progress(try habit("every day", [25])) == "done today")
        #expect(HabitText.progress(try habit("every mon,wed")) == "", "Friday is not one of its days")
        #expect(HabitText.progress(try habit("3x week", [22])) == "1 of 3")
        #expect(HabitText.progress(try habit("often")) == "Goal can’t be read")
    }

    @Test func todaySaysTheGoalAndWhereThePeriodIsLongerHowFar() throws {
        #expect(HabitText.todayDetail(try habit("every day")) == "every day")
        #expect(HabitText.todayDetail(try habit("4x week", [22])) == "4× a week, 1 of 4")
        #expect(HabitText.todayDetail(try habit("10x month")) == "10× a month, 0 of 10")
        #expect(HabitText.todayDetail(try habit("every week")) == "every week, 0 of 1")
    }

    @Test func aRefusedCheckSpeaksOfTheDay() {
        #expect(HabitText.failure(.refused("anything")) == "The day could not be saved.")
        #expect(HabitText.failure(.locking) == TaskEditFailureText.message(.locking))
    }
}
