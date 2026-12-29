import Testing

@testable import TasksKit

/// One box per week or month of the goal in the detail of a habit (#1435).
@Suite struct HabitOverviewPeriodTests {
    private func day(_ text: String) throws -> TaskDate { try #require(TaskDate(text)) }

    private func boxes(_ goal: String, _ days: [String], today: String) throws -> [HabitOverviewPeriod] {
        HabitOverviewPeriod.last(
            goal: HabitGoal(goal), days: Set(try days.map(day)), today: try day(today))
    }

    @Test func aWeekGoalHasTheLast52WeeksAndTheRunningOneIsLast() throws {
        // 2027-01-06 is a Wednesday; the boxes reach over the change of the year.
        let boxes = try boxes("3x week", ["2027-01-05"], today: "2027-01-06")
        #expect(boxes.count == 52)
        #expect(boxes.last?.start == (try day("2027-01-04")))
        #expect(boxes.last?.end == (try day("2027-01-10")))
        #expect(boxes.last?.isRunning == true)
        #expect(boxes.filter(\.isRunning).count == 1)
        #expect(boxes[50].start == (try day("2026-12-28")))
        #expect(boxes[50].end == (try day("2027-01-03")))
        #expect(boxes.first?.start == (try day("2026-01-12")))
    }

    @Test func aWeekIsMetPartlyMetNotMetOrBeforeTheStart() throws {
        let boxes = try boxes(
            "3x week",
            ["2026-11-30", "2026-12-07", "2026-12-08", "2026-12-09", "2026-12-21", "2026-12-24"],
            today: "2026-12-24")
        #expect(boxes.suffix(5).map(\.mark) == [.beforeStart, .partlyMet, .met, .notMet, .partlyMet])
        #expect(boxes.suffix(4).map(\.done) == [1, 3, 0, 2])
        #expect(boxes.dropLast(4).allSatisfy { $0.mark == .beforeStart })
    }

    @Test func aRecordWithoutADayHasOnlyTheRunningPeriodStarted() throws {
        let boxes = try boxes("every week", [], today: "2026-12-24")
        #expect(boxes.last?.mark == .notMet)
        #expect(boxes.dropLast().allSatisfy { $0.mark == .beforeStart })
    }

    @Test func aDayToComeDoesNotCount() throws {
        let boxes = try boxes("2x week", ["2026-12-22", "2026-12-26"], today: "2026-12-24")
        #expect(boxes.last?.done == 1)
        #expect(boxes.last?.mark == .partlyMet)
    }

    @Test func aMonthGoalHasTheLast24Months() throws {
        let boxes = try boxes(
            "2x month", ["2026-11-02", "2026-12-01", "2026-12-31", "2027-01-03"], today: "2027-01-15")
        #expect(boxes.count == 24)
        #expect(boxes.first?.start == (try day("2025-02-01")))
        #expect(boxes.suffix(3).map(\.mark) == [.partlyMet, .met, .partlyMet])
        #expect(boxes[22].start == (try day("2026-12-01")))
        #expect(boxes[22].end == (try day("2026-12-31")))
        #expect(boxes[20].mark == .beforeStart)
    }

    @Test func aGoalOfDaysHasNoBoxesOfPeriods() throws {
        for goal in ["every day", "every mon,fri", "often"] {
            #expect(try boxes(goal, ["2026-12-01"], today: "2026-12-24").isEmpty)
        }
    }
}
