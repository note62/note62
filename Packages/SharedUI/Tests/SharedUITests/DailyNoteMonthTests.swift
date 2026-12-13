import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A fixed calendar: nothing here depends on the clock or on the settings of the machine.
private func gregorian(firstWeekday: Int, locale: String = "en_US", zone: String = "Europe/Prague") -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
    calendar.locale = Locale(identifier: locale)
    calendar.firstWeekday = firstWeekday
    return calendar
}

private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, in calendar: Calendar) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? Date()
}

private func month(
    _ calendar: Calendar, containing anchor: Date, today: Date, selected: Date? = nil,
    withNotes notes: Set<Int> = []
) -> DailyNoteMonth {
    DailyNoteMonth(
        containing: anchor, calendar: calendar, today: today, selected: selected,
        hasNote: { notes.contains(calendar.component(.day, from: $0) + 100 * calendar.component(.month, from: $0)) })
}

@Suite struct DailyNoteMonthTests {
    @Test func theGridStartsOnTheFirstWeekdayOfTheCalendar() {
        let sunday = gregorian(firstWeekday: 1)
        let monday = gregorian(firstWeekday: 2)
        let anchor = date(2026, 12, 11, in: sunday)
        let bySunday = month(sunday, containing: anchor, today: anchor)
        let byMonday = month(monday, containing: anchor, today: anchor)
        #expect(bySunday.weekdaySymbols == ["S", "M", "T", "W", "T", "F", "S"])
        #expect(byMonday.weekdaySymbols == ["M", "T", "W", "T", "F", "S", "S"])
        #expect(byMonday.weekdayNames.first == "Monday")
        #expect(bySunday.weeks.count == 6)
        #expect(bySunday.weeks.allSatisfy { $0.count == 7 })
        // 2026-12-01 is a Tuesday.
        #expect(bySunday.weeks[0].first?.date == date(2026, 11, 29, in: sunday))
        #expect(byMonday.weeks[0].first?.date == date(2026, 11, 30, in: monday))
        #expect(bySunday.weeks[5].last?.date == date(2027, 1, 9, in: sunday))
    }

    @Test func aMonthThatStartsOnTheFirstWeekdayHasNoDaysBefore() {
        let sunday = gregorian(firstWeekday: 1)
        let monday = gregorian(firstWeekday: 2)
        let anchor = date(2026, 2, 14, in: sunday)
        // 2026-02-01 is a Sunday.
        let bySunday = month(sunday, containing: anchor, today: anchor)
        #expect(bySunday.weeks[0].first?.date == date(2026, 2, 1, in: sunday))
        #expect(bySunday.weeks[0].allSatisfy { $0.isInMonth })
        let byMonday = month(monday, containing: anchor, today: anchor)
        #expect(byMonday.weeks[0].first?.date == date(2026, 1, 26, in: monday))
        #expect(byMonday.weeks[0].prefix(6).allSatisfy { !$0.isInMonth })
        #expect(byMonday.weeks[0].last?.isInMonth == true)
    }

    @Test func daysOutsideTheMonthAreMarkedAndTheMonthHasAllItsDays() {
        let calendar = gregorian(firstWeekday: 2)
        let anchor = date(2026, 12, 11, in: calendar)
        let shown = month(calendar, containing: anchor, today: anchor)
        let inMonth = shown.weeks.joined().filter(\.isInMonth)
        #expect(inMonth.map(\.number) == Array(1...31))
        #expect(shown.weeks[0].first?.isInMonth == false)
        #expect(shown.weeks[0].first?.number == 30)
        #expect(shown.title == "December 2026")
        #expect(shown.monthStart == date(2026, 12, 1, in: calendar))
    }

    @Test func leapDayAndEndOfYearAreInTheirMonths() {
        let calendar = gregorian(firstWeekday: 2)
        let leap = month(calendar, containing: date(2028, 2, 3, in: calendar), today: date(2028, 2, 3, in: calendar))
        #expect(leap.weeks.joined().filter(\.isInMonth).map(\.number) == Array(1...29))
        let december = month(
            calendar, containing: date(2026, 12, 31, hour: 23, in: calendar), today: date(2026, 1, 1, in: calendar))
        #expect(december.monthStart == date(2026, 12, 1, in: calendar))
        #expect(december.weeks.joined().filter(\.isInMonth).count == 31)
    }

    @Test func todayTheSelectedDayAndTheDaysWithANoteAreMarked() {
        let calendar = gregorian(firstWeekday: 2)
        let anchor = date(2026, 12, 1, in: calendar)
        // Any moment of the day is that day: late evening today, the selected day at another hour.
        let shown = month(
            calendar, containing: anchor, today: date(2026, 12, 11, hour: 23, in: calendar),
            selected: date(2026, 12, 14, hour: 1, in: calendar), withNotes: [1211, 1214, 1230, 1102])
        let days = Array(shown.weeks.joined())
        #expect(days.filter(\.isToday).map(\.number) == [11])
        #expect(days.filter(\.isSelected).map(\.number) == [14])
        // The days of the other months in the grid ask too: 2 November is not in the grid, 30 November is.
        #expect(days.filter(\.hasNote).map(\.number) == [11, 14, 30])
        #expect(days.first { $0.number == 11 }?.hasNote == true)
    }

    @Test func todayIsNotMarkedInAnotherMonthAndNothingIsSelectedWithoutADailyNote() {
        let calendar = gregorian(firstWeekday: 2)
        let shown = month(
            calendar, containing: date(2026, 5, 10, in: calendar), today: date(2026, 12, 11, in: calendar))
        #expect(shown.weeks.joined().allSatisfy { !$0.isToday && !$0.isSelected && !$0.hasNote })
    }

    @Test func todayShowsInTheGridOfTheNeighbourMonthToo() {
        let calendar = gregorian(firstWeekday: 2)
        // 30 November is in the first week of the December grid.
        let shown = month(
            calendar, containing: date(2026, 12, 11, in: calendar), today: date(2026, 11, 30, in: calendar))
        let today = shown.weeks.joined().first { $0.isToday }
        #expect(today?.number == 30)
        #expect(today?.isInMonth == false)
    }

    @Test func movingByMonthsKeepsTheFirstOfTheMonthAcrossTheYear() {
        let calendar = gregorian(firstWeekday: 2)
        let anchor = date(2026, 12, 31, in: calendar)
        #expect(DailyNoteMonth.month(1, from: anchor, calendar: calendar) == date(2027, 1, 1, in: calendar))
        #expect(DailyNoteMonth.month(-12, from: anchor, calendar: calendar) == date(2025, 12, 1, in: calendar))
        let march = date(2026, 3, 31, in: calendar)
        #expect(DailyNoteMonth.month(-1, from: march, calendar: calendar) == date(2026, 2, 1, in: calendar))
    }

    @Test func theDaysOfAChangeOfSummerTimeAreAllThere() {
        // 2026-03-29 has 23 hours in Prague; the days around it must not be skipped or doubled.
        let calendar = gregorian(firstWeekday: 2)
        let shown = month(
            calendar, containing: date(2026, 3, 10, in: calendar), today: date(2026, 3, 10, in: calendar))
        #expect(shown.weeks.joined().filter(\.isInMonth).map(\.number) == Array(1...31))
        #expect(Set(shown.weeks.joined().map(\.date)).count == 42)
    }

    @Test func theNamesFollowTheLocale() {
        let czech = gregorian(firstWeekday: 2, locale: "cs_CZ")
        let shown = month(czech, containing: date(2026, 12, 11, in: czech), today: date(2026, 12, 11, in: czech))
        #expect(shown.weekdayNames.first == "pondělí")
        #expect(shown.title.hasSuffix("2026"))
        #expect(shown.title.lowercased().contains("prosinec"))
        #expect(DailyNoteMonth.longName(of: date(2026, 12, 11, in: czech), calendar: czech).contains("11"))
    }
}

@Suite @MainActor struct DailyNoteMonthSessionTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeSession(folder)
        session.now = { date(2026, 12, 11, in: NoteDates.calendar) }
        return session
    }

    @Test func daysWithANoteAreTheOnesTheDailyCommandWouldOpen() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-03.md", "a\n")
        try folder.write("Journal/2026-12-11.md.n62lock", "locked\n")
        try folder.write("Journal/not-a-day.md", "b\n")
        try folder.write("Elsewhere/2026-12-05.md", "c\n")
        let session = try await session(folder)
        let calendar = VaultSession.dailyCalendar(firstWeekday: 2, locale: Locale(identifier: "en_US"))
        let shown = session.dailyNoteMonth(
            containing: date(2026, 12, 1, in: calendar), calendar: calendar, today: date(2026, 12, 11, in: calendar))
        let withNote = shown.weeks.joined().filter(\.hasNote).map(\.number)
        #expect(withNote == [3, 11])
        session.stop()
    }

    @Test func theOpenDailyNoteIsTheSelectedDayAndOtherNotesSelectNothing() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-03.md", "a\n")
        try folder.write("Inbox/idea.md", "b\n")
        let session = try await session(folder)
        let calendar = VaultSession.dailyCalendar(firstWeekday: 2, locale: Locale(identifier: "en_US"))
        let anchor = date(2026, 12, 1, in: calendar)
        let today = date(2026, 12, 11, in: calendar)
        session.open("Journal/2026-12-03.md")
        let selected = session.dailyNoteMonth(containing: anchor, calendar: calendar, today: today)
        #expect(selected.weeks.joined().filter(\.isSelected).map(\.number) == [3])
        session.open("Inbox/idea.md")
        let none = session.dailyNoteMonth(containing: anchor, calendar: calendar, today: today)
        #expect(none.weeks.joined().allSatisfy { !$0.isSelected })
        session.stop()
    }

    @Test func aDayWithoutANoteIsCreatedByOpeningItAndThenHasOne() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        let calendar = VaultSession.dailyCalendar(firstWeekday: 2, locale: Locale(identifier: "en_US"))
        let day = date(2026, 12, 20, in: calendar)
        #expect(!session.hasDailyNote(on: day))
        #expect(await session.openDailyNote(for: day) == "Journal/2026-12-20.md")
        #expect(session.hasDailyNote(on: day))
        #expect(session.openDailyNoteDate == day)
        session.stop()
    }

    @Test func withoutDailyNotesNoDayHasANote() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-03.md", "a\n")
        let session = try await session(folder)
        try session.vault.setFolderRole(.journal, unused: true)
        session.folderRolesDidChange()
        #expect(!session.hasDailyNote(on: date(2026, 12, 3, in: NoteDates.calendar)))
        session.stop()
    }
}
