import Foundation
import TasksKit

/// The text of a date chip, `@2026-12-11` or `@2026-12-11 09:30`, and how urgent it is.
public enum DateChip {
    public enum Urgency: Sendable, Equatable {
        case overdue
        case today
        case later
    }

    /// The date of the text, or `nil` when it is not a valid date. Without a time the day counts from its start.
    public static func parse(_ text: String, calendar: Calendar = .gregorianLocal) -> Date? {
        var body = Substring(text)
        if body.hasPrefix("@") { body = body.dropFirst() }
        let parts = body.split(separator: " ", omittingEmptySubsequences: true)
        guard let day = parts.first, parts.count <= 2 else { return nil }
        let numbers = day.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard numbers.count == 3, let year = numbers[0], let month = numbers[1], let dayOfMonth = numbers[2] else {
            return nil
        }
        var components = DateComponents(year: year, month: month, day: dayOfMonth)
        if parts.count == 2 {
            let time = parts[1].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
            guard time.count == 2, let hour = time[0], let minute = time[1] else { return nil }
            components.hour = hour
            components.minute = minute
        }
        guard let date = calendar.date(from: components),
            calendar.dateComponents([.year, .month, .day], from: date)
                == DateComponents(year: year, month: month, day: dayOfMonth)
        else { return nil }
        return date
    }

    /// Whether the text carries a time (`@2026-12-11 09:30`).
    public static func hasTime(_ text: String) -> Bool {
        text.split(separator: " ", omittingEmptySubsequences: true).count == 2
    }

    /// How urgent the date of the text is now (`parse` and `urgency` in one).
    public static func urgency(
        ofText text: String, now: Date = Date(), calendar: Calendar = .gregorianLocal
    ) -> Urgency? {
        let time = hasTime(text)
        return parse(text, calendar: calendar).map { urgency(of: $0, hasTime: time, now: now, calendar: calendar) }
    }

    /// The same classification as the task views (`TaskViewContext.isOverdue`): a day before today is overdue, so is
    /// today at a time that has come; a date without a time is today for the whole day.
    public static func urgency(
        of date: Date, hasTime: Bool = false, now: Date = Date(), calendar: Calendar = .gregorianLocal
    ) -> Urgency {
        let unit: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        let parts = calendar.dateComponents(unit, from: date)
        guard let context = TaskViewContext(now: now, timeZone: calendar.timeZone),
            let day = TaskDate(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        else { return date < now ? .overdue : .later }
        let time = hasTime ? TaskTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0) : nil
        if context.isOverdue(TaskDue(date: day, time: time)) { return .overdue }
        return day == context.today ? .today : .later
    }
}
