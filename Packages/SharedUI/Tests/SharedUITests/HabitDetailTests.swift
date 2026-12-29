import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// The numbers and the words of the detail of a habit (#1052).
@Suite struct HabitDetailFiguresTests {
    private func day(_ text: String) throws -> TaskDate { try #require(TaskDate(text)) }

    private func figures(
        _ goal: String, _ days: [String], today: String, month: String
    ) throws -> HabitDetailFigures {
        HabitDetailFigures(
            HabitDetailRequest(
                goal: HabitGoal(goal), days: Set(try days.map(day)), today: try day(today), month: try day(month)))
    }

    /// Both changes of the summer time of 2026 fall on a Sunday.
    @Test(arguments: [("2026-03-01", 31, 6), ("2026-10-01", 31, 3), ("2026-12-01", 31, 1), ("2027-02-01", 28, 0)])
    func theMonthStartsOnMondayAndHasEveryDayOnce(first: String, length: Int, lead: Int) throws {
        let month = try figures("every day", [], today: "2027-03-01", month: first).month
        let days = month.joined().compactMap { $0?.date }
        #expect(days == (0..<length).compactMap { try? day(first).adding(days: $0) })
        #expect(month.allSatisfy { $0.count == 7 && $0.contains { $0 != nil } })
        #expect(month.first?.prefix { $0 == nil }.count == lead)
    }

    @Test func theMonthMarksWhatTheRecordSays() throws {
        let figures = try figures(
            "3x week", ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-08"], today: "2026-12-16",
            month: "2026-12-01")
        let marks = Dictionary(figures.month.joined().compactMap { $0.map { ($0.date.day, $0.mark) } }) { a, _ in a }
        #expect(marks[1] == .done && marks[8] == .done)
        #expect(marks[4] == .empty, "a met week misses nothing")
        #expect(marks[7] == .missed && marks[13] == .missed, "a finished week that was not met")
        #expect(marks[14] == .empty, "the running week")
        #expect(marks[17] == .future && marks[31] == .future)
        #expect(figures.weeks.count == 12 && figures.weeks.allSatisfy { $0.count == 7 })
        #expect(figures.weeks.last?.first?.date == (try day("2026-12-14")))
        #expect(figures.statistics.total == 4)
    }

    @Test func aLongHistoryKeepsTheMarksOfAnOldMonth() throws {
        let start = try day("2016-01-01")
        let days = (0..<4_000).filter { $0 % 2 == 0 }.compactMap { start.adding(days: $0)?.description }
        let figures = try figures("every day", days, today: "2026-12-25", month: "2016-03-01")
        let month = figures.month.joined().compactMap { $0 }
        #expect(month.count == 31)
        #expect(month.allSatisfy { $0.mark == .done || $0.mark == .missed })
        #expect(figures.statistics.total == 2_000)
    }

    @Test func theWordsFollowTheGoal() throws {
        let english = Locale(identifier: "en_US")
        #expect(HabitDetailText.weekdays(locale: english).first == "Mon")
        #expect(HabitDetailText.goal(HabitGoal("every mon,fri"), locale: english) == "Mon, Fri")
        #expect(HabitDetailText.goal(HabitGoal("often"), locale: english) == nil)
        let today = try day("2026-12-25")
        let unreadable = try #require(Habit(path: "A.md", text: "---\nhabit: often\n---\n", today: today))
        #expect(HabitDetailText.summary(unreadable, locale: english).contains("“often”."))
        let cell = HabitOverviewDay.days(
            from: try day("2026-12-25"), through: try day("2026-12-25"), goal: .daily,
            days: [try day("2026-12-25")], today: try day("2026-12-25"))
        let spoken = HabitDetailText.day(try #require(cell.first), today: try day("2026-12-25"), locale: english)
        #expect(spoken == "Friday, December 25, 2026, today, done")
    }
}

/// The detail of one habit over a session.
@MainActor
@Suite struct HabitDetailModelTests {
    private func day(_ offset: Int) throws -> TaskDate {
        try #require(TaskDate(Date(), in: .current)?.adding(days: offset))
    }

    private func note(_ goal: String, _ days: [TaskDate] = []) -> String {
        "---\nhabit: \(goal)\n---\n## !record\n" + days.map { "- \($0)\n" }.joined()
    }

    @Test func aDayIsAddedAndRemovedAndAChangeFromOutsideShows() async throws {
        let folder = try TempFolder()
        try folder.write("Read.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })
        let model = HabitDetailModel(session: session, path: "Read.md")
        await model.refresh()
        #expect(model.figures?.statistics.total == 0)

        model.toggle(try day(-3))
        model.toggle(try day(1))
        #expect(model.habit?.days == [try day(-3)], "a day to come cannot be chosen")
        await model.refresh()
        #expect(model.figures?.statistics.total == 1)
        model.toggle(try day(-3))
        #expect(session.removeHabitDay(try #require(model.removal)))
        #expect(model.habit?.days == [])

        try folder.write("Read.md", note("3x week", [try day(0), try day(-1)]))
        #expect(await eventually { model.habit?.days.count == 2 })
        await model.refresh()
        #expect(model.figures?.statistics.unit == .weeks)
    }

    @Test func theMonthOfTodayFollowsMidnightAndAChosenOneStays() async throws {
        let folder = try TempFolder()
        try folder.write("Read.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })
        session.now = { Date(timeIntervalSince1970: 1_798_718_400) }  // 2026-12-31, noon UTC
        let model = HabitDetailModel(session: session, path: "Read.md")
        #expect(model.month == TaskDate("2026-12-01"))
        #expect(!model.canShowNextMonth)
        model.showMonth(offset: 1)
        #expect(model.month == TaskDate("2026-12-01"), "no month to come")

        session.now = { Date(timeIntervalSince1970: 1_798_804_800) }
        session.dayDidChange()
        #expect(model.month == TaskDate("2027-01-01"))
        #expect(model.request?.today == TaskDate("2027-01-01"))

        model.showMonth(offset: -1)
        #expect(model.month == TaskDate("2026-12-01") && model.canShowNextMonth)
        session.now = { Date(timeIntervalSince1970: 1_801_483_200) }
        #expect(model.month == TaskDate("2026-12-01"))
        model.showMonth(offset: 1)
        model.showMonth(offset: 1)
        #expect(model.month == TaskDate("2027-02-01") && !model.canShowNextMonth)
    }

    @Test(arguments: ["delete", "move", "lock", "key"])
    func aNoteThatIsNoHabitAnyMoreIsGone(change: String) async throws {
        let folder = try TempFolder()
        try folder.write("Read.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })
        let model = HabitDetailModel(session: session, path: "Read.md")
        #expect(model.habit != nil)

        let file = folder.url.appendingPathComponent("Read.md")
        switch change {
        case "delete": try FileManager.default.removeItem(at: file)
        case "move": try FileManager.default.moveItem(at: file, to: folder.url.appendingPathComponent("Other.md"))
        case "lock":
            try FileManager.default.moveItem(at: file, to: folder.url.appendingPathComponent("Read.md.n62lock"))
        default: try folder.write("Read.md", "No habit any more.\n")
        }
        #expect(await eventually { model.habit == nil })
        #expect(model.request == nil)
        model.toggle(try day(0))
        #expect(!FileManager.default.fileExists(atPath: file.path) || change == "key")
    }

    @Test func aRefusedEditIsReported() async throws {
        let folder = try TempFolder()
        let text = "---\nhabit: every day\n---\n```\nnever closed\n"
        try folder.write("Code.md", text)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })
        let model = HabitDetailModel(session: session, path: "Code.md")
        #expect(model.failureMessage == nil)

        model.toggle(try day(0))
        #expect(model.failureMessage == "The day could not be saved.")
        #expect(try session.vault.readNote(at: "Code.md") == text)
    }
}
