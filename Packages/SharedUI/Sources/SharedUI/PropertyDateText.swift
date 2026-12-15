import Foundation
import TasksKit

/// The date of a date property as the person reads and types it: in the order of the locale, without padding
/// (`1. 1. 2027` in Czech, `1/1/2027` in US English). The note keeps `YYYY-MM-DD` (`TaskDate.description`).
public enum PropertyDateText {
    /// The day as text in the form of the locale.
    public static func text(for date: TaskDate, locale: Locale = .current) -> String {
        guard let day = calendar.date(from: DateComponents(year: date.year, month: date.month, day: date.day)) else {
            return date.description
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern(locale)
        return formatter.string(from: day)
    }

    /// The day written in the field: three numbers in the order of the locale (`1. 1. 2027`, `1.1.2027`, any
    /// separator) or `YYYY-MM-DD`. Nil for anything else, including a day that does not exist and a short year.
    public static func date(from input: String, locale: Locale = .current) -> TaskDate? {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if let iso = TaskDate(trimmed) { return iso }
        let groups = trimmed.split(whereSeparator: { !$0.isNumber }).map(String.init)
        guard groups.count == 3, groups.allSatisfy({ $0.count <= 4 }) else { return nil }
        let numbers = groups.compactMap(decimal)
        let order = fieldOrder(locale)
        guard numbers.count == 3, let y = order.firstIndex(of: "y"), let m = order.firstIndex(of: "M"),
            let d = order.firstIndex(of: "d"), groups[y].count == 4
        else { return nil }
        return TaskDate(year: numbers[y], month: numbers[m], day: numbers[d])
    }

    /// A number written in the decimal digits of any script (`2027`, `٢٠٢٧`), as the formatter of the locale writes
    /// it. Nil for anything else (`²`, `½`).
    private static func decimal(_ group: String) -> Int? {
        var value = 0
        for character in group {
            guard character.unicodeScalars.count == 1,
                character.unicodeScalars.first?.properties.numericType == .decimal,
                let digit = character.wholeNumberValue
            else { return nil }
            value = value * 10 + digit
        }
        return value
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// The pattern of the locale for a year, a month and a day, with the day and the month as short as possible
    /// (`d. M. y`, `M/d/y`).
    private static func pattern(_ locale: Locale) -> String {
        let template = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "y-M-d"
        return template.replacingOccurrences(of: "dd", with: "d").replacingOccurrences(of: "MM", with: "M")
    }

    /// The letters `y`, `M` and `d` in the order the locale writes them.
    private static func fieldOrder(_ locale: Locale) -> [Character] {
        var order: [Character] = []
        for letter in pattern(locale) where "yMd".contains(letter) && !order.contains(letter) {
            order.append(letter)
        }
        return order
    }
}
