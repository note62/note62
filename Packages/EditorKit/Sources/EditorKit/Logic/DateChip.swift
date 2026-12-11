import Foundation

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

    public static func urgency(of date: Date, now: Date = Date(), calendar: Calendar = .gregorianLocal) -> Urgency {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        return date < now ? .overdue : .later
    }
}
