import Foundation
import TasksKit
import ViewsKit

// What the calendar of tasks (docs/18) needs besides ``CalendarModel``: the months and weeks of the calendar of the
// region, the day a one-day list shows and the move of a task to a picked date.

/// Months of a calendar as ranges of Gregorian ``TaskDate``s (the dates written in the files).
public enum CalendarMonths {
    /// The Gregorian calendar with weeks from Monday: the calendar of the Mac view.
    public static var monday: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }

    /// Noon of the day in the time zone of `calendar`, so that a changed clock never moves it to another day.
    public static func instant(_ day: TaskDate, in calendar: Calendar) -> Date {
        let parts = DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
        return gregorian(calendar).date(from: parts) ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    /// The first day of the month of `day` in `calendar`.
    public static func start(of day: TaskDate, in calendar: Calendar) -> TaskDate {
        guard let month = calendar.dateInterval(of: .month, for: instant(day, in: calendar)) else { return day }
        return date(month.start.addingTimeInterval(43_200), in: calendar) ?? day
    }

    /// The first day of the month `offset` months from the one that starts on `month`.
    public static func month(_ month: TaskDate, offset: Int, in calendar: Calendar) -> TaskDate? {
        calendar.date(byAdding: .month, value: offset, to: instant(month, in: calendar))
            .flatMap { date($0, in: calendar) }
            .map { start(of: $0, in: calendar) }
    }

    /// Whole weeks around the month that starts on `month`, from the first day of the week of `calendar`.
    public static func grid(month: TaskDate, in calendar: Calendar) -> CalendarRange {
        let next = self.month(month, offset: 1, in: calendar)
        let last = next?.adding(days: -1) ?? month
        func column(_ day: TaskDate) -> Int {
            let weekday = gregorian(calendar).component(.weekday, from: instant(day, in: calendar))
            return (weekday - calendar.firstWeekday + 7) % 7
        }
        return (month.adding(days: -column(month)) ?? month)...(last.adding(days: 6 - column(last)) ?? last)
    }

    /// The number of the day in its month of `calendar`.
    public static func number(of day: TaskDate, in calendar: Calendar) -> Int {
        calendar.component(.day, from: instant(day, in: calendar))
    }

    /// A date written the way `style` says, in the calendar and the time zone of `calendar`.
    public static func text(
        _ day: TaskDate, _ style: Date.FormatStyle, in calendar: Calendar, locale: Locale
    ) -> String {
        var style = style.locale(locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return instant(day, in: calendar).formatted(style)
    }

    private static func gregorian(_ calendar: Calendar) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = calendar.timeZone
        return result
    }

    private static func date(_ instant: Date, in calendar: Calendar) -> TaskDate? {
        TaskDate(instant, in: calendar.timeZone)
    }
}

extension ViewPanelModel {
    /// Makes the month and the weeks follow `calendar` (the one of the region on iPhone and iPad) and evaluates
    /// again. The shown month is the one of the calendar that holds the day it started on, or of today at first.
    public func use(calendar: Calendar) async {
        guard calendar != self.calendar else { return }
        let isFirst = self.calendar == CalendarMonths.monday
        self.calendar = calendar
        let anchor = isFirst ? today : (selectedDay ?? month)
        month = CalendarMonths.start(of: anchor, in: calendar)
        await reload()
    }

    /// Whether `day` belongs to the shown month (the others are the ends of the neighbouring months).
    public func isInShownMonth(_ day: TaskDate) -> Bool {
        CalendarMonths.start(of: day, in: calendar) == month
    }

    /// The day a one-day list shows: the chosen one, else today, else the first of the month.
    public var chosenDay: TaskDate {
        selectedDay ?? (isInShownMonth(today) ? today : month)
    }

    /// Gives a task the date picked for it. `snapshot` is taken when the picker is opened (``dragSnapshot()``), so
    /// a note changed meanwhile refuses the move.
    public func moveEntry(_ entryID: String, snapshot: UUID, to due: TaskDue) async {
        await moveEntry(entryID, snapshot: snapshot) { try $0.edit(movingEntry: entryID, to: due) }
    }
}
