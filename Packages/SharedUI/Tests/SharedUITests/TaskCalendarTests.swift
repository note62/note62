import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

private func region(_ zone: String, firstWeekday: Int, _ id: Calendar.Identifier = .gregorian) -> Calendar {
    var calendar = Calendar(identifier: id)
    calendar.timeZone = TimeZone(identifier: zone)!
    calendar.firstWeekday = firstWeekday
    return calendar
}

private func day(_ text: String) -> TaskDate { TaskDate(text)! }

/// The months and weeks of the calendar of the region (docs/18, iPhone and iPad).
struct CalendarMonthsTests {
    @Test func weeksStartOnTheFirstDayOfTheRegion() {
        let month = day("2026-12-01")
        let monday = CalendarMonths.grid(month: month, in: region("Europe/Prague", firstWeekday: 2))
        #expect(monday == day("2026-11-30")...day("2027-01-03"))
        let sunday = CalendarMonths.grid(month: month, in: region("America/New_York", firstWeekday: 1))
        #expect(sunday == day("2026-11-29")...day("2027-01-02"))
        let saturday = CalendarMonths.grid(month: month, in: region("Asia/Dubai", firstWeekday: 7))
        #expect(saturday == day("2026-11-28")...day("2027-01-01"))
    }

    /// Both changes of the clock of 2027 in Prague: no day is lost or doubled.
    @Test(arguments: ["2027-03-01", "2027-10-01"]) func aChangedClockKeepsEveryDay(_ first: String) {
        let calendar = region("Europe/Prague", firstWeekday: 2)
        let range = CalendarMonths.grid(month: day(first), in: calendar)
        var days: [TaskDate] = [range.lowerBound]
        while let next = days.last?.adding(days: 1), next <= range.upperBound { days.append(next) }
        #expect(days.count % 7 == 0)
        for date in days {
            #expect(TaskDate(CalendarMonths.instant(date, in: calendar), in: calendar.timeZone) == date)
        }
        #expect(CalendarMonths.number(of: day("2027-03-28"), in: calendar) == 28)
    }

    @Test func monthsFollowTheCalendarOfTheRegion() {
        let persian = region("Asia/Tehran", firstWeekday: 7, .persian)
        // 1 Dey 1405 is 22 December 2026.
        let start = CalendarMonths.start(of: day("2026-12-23"), in: persian)
        #expect(start == day("2026-12-22"))
        #expect(CalendarMonths.number(of: day("2026-12-23"), in: persian) == 2)
        #expect(CalendarMonths.month(start, offset: -1, in: persian) == day("2026-11-22"))
        let gregorian = region("Europe/Prague", firstWeekday: 2)
        #expect(CalendarMonths.month(day("2026-12-01"), offset: 1, in: gregorian) == day("2027-01-01"))
    }
}

/// The calendar view as iPhone and iPad use it: the chosen day, the order in it and the move to a picked date.
@MainActor
struct TaskCalendarViewTests {
    private static let note = """
        # Plan

        - [ ] Later @2026-12-12 15:00
        - [ ] Whole day @2026-12-12
        - [ ] Early @2026-12-12 08:30
        - [ ] Weekly @2026-12-10 every week
        - [ ] Someday

        """

    private func open() async throws -> (ViewPanelModel, TempFolder) {
        let folder = try TempFolder()
        try folder.write("T/Plan.md", Self.note)
        let session = try await makeIndexedSession(folder)
        // 10 December 2026, noon UTC.
        session.now = { Date(timeIntervalSince1970: 1_796_904_000) }
        guard case .success(let definition) = ViewDefinition.parse(block: "type: calendar") else {
            throw ViewEditError.unknownLane("")
        }
        let model = ViewPanelModel(
            vault: session.vault, index: session.index, definition: definition, now: session.now,
            defaults: TestDefaults("TaskCalendarViewTests").defaults)
        await model.use(calendar: region("UTC", firstWeekday: 1))
        await model.reload()
        return (model, folder)
    }

    private func entry(_ model: ViewPanelModel, _ text: String, on date: String) throws -> CalendarEntry {
        let calendar = try #require(model.displayedCalendar)
        return try #require(calendar.day(day(date))?.entries.first { $0.text.hasPrefix(text) })
    }

    private func file(_ folder: TempFolder) throws -> String {
        try #require(String(bytes: try folder.read("T/Plan.md"), encoding: .utf8))
    }

    @Test func aDayListsTasksWithoutATimeFirstThenByTime() async throws {
        let (model, _) = try await open()
        let calendar = try #require(model.displayedCalendar)
        let names = try #require(calendar.day(day("2026-12-12"))).entries.map(\.text)
        #expect(names.map { $0.prefix(5) } == ["Whole", "Early", "Later"])
        #expect(calendar.days.first?.date == day("2026-11-29"))
        #expect(calendar.undated.map(\.text) == ["Someday"])
    }

    @Test func theChosenDayIsTodayInItsMonthAndTheFirstElsewhere() async throws {
        let (model, _) = try await open()
        #expect(model.chosenDay == day("2026-12-10"))
        model.selectedDay = day("2026-12-12")
        #expect(model.chosenDay == day("2026-12-12"))
        await model.showMonth(offset: 1)
        #expect(model.chosenDay == day("2027-01-01"))
        await model.showCurrentMonth()
        #expect(model.chosenDay == day("2026-12-10"))
    }

    @Test func aPickedDateMovesTheTaskAndAnUndatedOneGetsOne() async throws {
        let (model, folder) = try await open()
        let timed = try entry(model, "Early", on: "2026-12-12")
        await model.moveEntry(
            timed.id, snapshot: model.dragSnapshot(), to: TaskDue(date: day("2026-12-20"), time: timed.due?.time))
        let undated = try #require(model.displayedCalendar?.undated.first)
        await model.moveEntry(undated.id, snapshot: model.dragSnapshot(), to: TaskDue(date: day("2026-12-21")))
        #expect(model.actionFailure == nil)
        #expect(try file(folder).contains("Early @2026-12-20 08:30"))
        #expect(try file(folder).contains("Someday @2026-12-21"))
    }

    @Test func aMoveOfAChangedNoteIsRefused() async throws {
        let (model, folder) = try await open()
        let task = try entry(model, "Early", on: "2026-12-12")
        // Taken when the picker opens; the note changes before "Set".
        let snapshot = model.dragSnapshot()
        try folder.write("T/Plan.md", "# Plan\n\nNothing\n")
        await model.moveEntry(task.id, snapshot: snapshot, to: TaskDue(date: day("2026-12-20")))
        let failure = try #require(model.actionFailure)
        // The message of the Mac for a task that is not where it was.
        let message = ViewMessages.failure(failure)
        #expect(
            message == ViewMessages.edit(.stale("T/Plan.md"))
                || message == ViewMessages.edit(.taskNotFound(path: "T/Plan.md", line: 2)))
        #expect(try file(folder) == "# Plan\n\nNothing\n")
    }

    @Test func aLaterOccurrenceOfARepeatedTaskCannotBeMoved() async throws {
        let (model, folder) = try await open()
        let preview = try entry(model, "Weekly", on: "2026-12-17")
        #expect(preview.isPreview)
        await model.moveEntry(preview.id, snapshot: model.dragSnapshot(), to: TaskDue(date: day("2026-12-18")))
        #expect(model.actionFailure != nil)
        #expect(try file(folder) == Self.note)
    }
}
