import Foundation
import LockKit
import VaultKit

/// The month the calendar of the daily notes shows (docs/09): a grid of whole weeks that starts on the first weekday
/// of the calendar, the day that is today, the day of the open daily note and the days that have a note. A pure
/// value: the calendar, today and the answer to "has the day a note" come in, nothing is read from the clock or from
/// the settings of the machine.
public struct DailyNoteMonth: Equatable, Sendable {
    /// A day of the grid.
    public struct Day: Equatable, Identifiable, Sendable {
        /// The day at noon, so that no time zone change moves it.
        public let date: Date
        /// The day of the month, as it is written in the cell.
        public let number: Int
        /// The day belongs to the shown month (the others fill the first and the last week).
        public let isInMonth: Bool
        public let isToday: Bool
        public let isSelected: Bool
        public let hasNote: Bool

        public var id: Date { date }
    }

    /// The weeks are always six, so that the block keeps its height when the month changes.
    public static let weekCount = 6

    /// The first day of the shown month, at noon.
    public let monthStart: Date
    /// The names of the weekdays in the order of the columns (the first weekday of the calendar comes first).
    public let weekdaySymbols: [String]
    /// The full names of the weekdays, in the same order, for the accessibility.
    public let weekdayNames: [String]
    /// The weeks of the grid, seven days each.
    public let weeks: [[Day]]
    /// The name of the month and the year ("December 2026").
    public let title: String

    /// - Parameters:
    ///   - date: any day of the month to show.
    ///   - calendar: the calendar of the grid (its first weekday, time zone and locale decide the look).
    ///   - today: the moment that is now.
    ///   - selected: the day of the open daily note, if a daily note is open.
    ///   - hasNote: whether the daily note of a day exists.
    public init(
        containing date: Date, calendar: Calendar, today: Date, selected: Date?, hasNote: (Date) -> Bool
    ) {
        let start = Self.monthStart(of: date, calendar: calendar)
        let gridStart = Self.gridStart(of: start, calendar: calendar)
        let month = calendar.component(.month, from: start)
        let todayKey = Self.key(today, calendar)
        let selectedKey = selected.map { Self.key($0, calendar) }
        var weeks: [[Day]] = []
        for week in 0..<Self.weekCount {
            weeks.append(
                (0..<7).map { column in
                    let day = Self.day(week * 7 + column, from: gridStart, calendar: calendar)
                    let key = Self.key(day, calendar)
                    return Day(
                        date: day, number: calendar.component(.day, from: day),
                        isInMonth: calendar.component(.month, from: day) == month, isToday: key == todayKey,
                        isSelected: key == selectedKey, hasNote: hasNote(day))
                })
        }
        self.monthStart = start
        self.weeks = weeks
        let first = calendar.firstWeekday - 1
        func rotated(_ names: [String]) -> [String] {
            guard names.count == 7 else { return names }
            return Array(names[first...] + names[..<first])
        }
        self.weekdaySymbols = rotated(calendar.veryShortStandaloneWeekdaySymbols)
        self.weekdayNames = rotated(calendar.standaloneWeekdaySymbols)
        self.title = Self.format(start, "LLLLy", calendar)
    }

    /// The month `months` after (negative: before) the month of `date`, as its first day at noon.
    public static func month(_ months: Int, from date: Date, calendar: Calendar) -> Date {
        let start = monthStart(of: date, calendar: calendar)
        let shifted = calendar.date(byAdding: .month, value: months, to: start) ?? start
        return monthStart(of: shifted, calendar: calendar)
    }

    /// The first day of the month of `date`, at noon.
    public static func monthStart(of date: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.year, .month], from: date)
        let first = calendar.date(from: parts) ?? date
        return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: first) ?? first
    }

    /// "Friday, December 11, 2026": the day written out, for the accessibility and the tooltips.
    public static func longName(of date: Date, calendar: Calendar) -> String {
        format(date, "EEEEdMMMMy", calendar)
    }

    // MARK: Helpers

    private struct DayKey: Equatable {
        let year: Int
        let month: Int
        let day: Int
    }

    private static func key(_ date: Date, _ calendar: Calendar) -> DayKey {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return DayKey(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    /// The first day of the first week of the grid: the first weekday on or before the first of the month.
    private static func gridStart(of monthStart: Date, calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: monthStart)
        let back = (weekday - calendar.firstWeekday + 7) % 7
        return day(-back, from: monthStart, calendar: calendar)
    }

    private static func day(_ days: Int, from date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        let shifted = calendar.date(byAdding: .day, value: days, to: start) ?? start
        return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: shifted) ?? shifted
    }

    private static func format(_ date: Date, _ template: String, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}

extension VaultSession {
    /// The calendar of the daily notes: the dates of the notes are always Gregorian in the time zone of the user
    /// (``NoteDates``); the first weekday and the language of the names follow the system and the app.
    public static func dailyCalendar(firstWeekday: Int, locale: Locale) -> Calendar {
        var calendar = NoteDates.calendar
        calendar.locale = locale
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    /// Whether the daily note of `date` exists (also locked, as ``openDailyNote(for:)`` finds it): the same path as
    /// the one the command opens.
    public func hasDailyNote(on date: Date) -> Bool {
        guard dailyNotesEnabled else { return false }
        let path = DailyNote.path(for: date, settings: settings)
        return root.item(at: path)?.kind == .note
            || root.item(at: path + "." + LockedFile.pathExtension)?.kind == .note
    }

    /// The day of the open note when it is a daily note, else `nil`.
    public var openDailyNoteDate: Date? {
        openNotePath.flatMap { DailyNote.date(forPath: $0, settings: settings) }
    }

    /// The month of the calendar for `anchor`, with the days of the notes of this vault.
    public func dailyNoteMonth(containing anchor: Date, calendar: Calendar, today: Date) -> DailyNoteMonth {
        DailyNoteMonth(
            containing: anchor, calendar: calendar, today: today, selected: openDailyNoteDate,
            hasNote: { hasDailyNote(on: $0) })
    }
}
