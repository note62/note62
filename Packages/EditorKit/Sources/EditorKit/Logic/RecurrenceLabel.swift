import Foundation
import TasksKit

/// The recurrence of a task as it is shown to the person (`Every week`, `Každé 2 týdny`, `Every week: Mon, Thu`),
/// from the localization resources. What is written in the file stays the token (`TaskRecurrence.token`), which is
/// syntax and is not translated (docs/07).
public enum RecurrenceLabel {
    public static func text(for recurrence: TaskRecurrence) -> String { text(for: recurrence, bundle: .module) }

    /// The language the texts of a repeat are in (the preferred localization of the bundle, which the app language can
    /// change), as a BCP 47 tag. It decides the plural forms, so it can differ from the locale of dates and numbers.
    public static var language: String {
        (Bundle.module.preferredLocalizations.first ?? "en").replacingOccurrences(of: "_", with: "-")
    }

    /// The short name of a day of the week (`Mon`, `Po`), as it is in the list of days of a repeat.
    public static func weekdayName(_ day: TaskWeekday) -> String {
        Bundle.module.localizedString(forKey: "recurrence.weekday.\(day.rawValue)", value: nil, table: nil)
    }

    static func text(for recurrence: TaskRecurrence, bundle: Bundle, language: String? = nil) -> String {
        func string(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }
        let locale = Locale(identifier: language ?? bundle.preferredLocalizations.first ?? "en")
        var result: String
        switch recurrence.rule {
        case .interval(let count, let unit):
            result = interval(count, unit, bundle: bundle, locale: locale)
        case .weekdays(let days, let weeks):
            let names = days.map { string("recurrence.weekday.\($0.rawValue)") }.joined(separator: ", ")
            if weeks == 1 {
                result = String(format: string("recurrence.weekdays"), names)
            } else {
                let every = interval(weeks, .week, bundle: bundle, locale: locale)
                result = String(format: string("recurrence.weeksOn"), every, names)
            }
        case .workdays:
            result = string("recurrence.workdays")
        }
        if recurrence.afterDone { result = String(format: string("recurrence.afterDone"), result) }
        switch recurrence.end {
        case .until(let date)?:
            result = String(format: string("recurrence.until"), result, dateText(date, locale: locale))
        case .count(let left)?:
            #if canImport(Darwin)
            let format = string("recurrence.remaining")
            result = String(format: string("recurrence.end"), result, String(format: format, locale: locale, left))
            #else
            result += " \(left)x"
            #endif
        case nil: break
        }
        return result
    }

    /// `Every 2 weeks`: the plural form follows the language the strings were taken from.
    private static func interval(_ count: Int, _ unit: TaskRecurrence.Unit, bundle: Bundle, locale: Locale) -> String {
        if count == 1 { return bundle.localizedString(forKey: "date.repeat.\(unit.rawValue)", value: nil, table: nil) }
        #if canImport(Darwin)
        let format = bundle.localizedString(forKey: "recurrence.interval.\(unit.rawValue)", value: nil, table: nil)
        return String(format: format, locale: locale, count)
        #else
        // Foundation outside Apple platforms has no plural rules (`.stringsdict`): the token of the file.
        return TaskRecurrence.interval(count: count, unit: unit).token
        #endif
    }

    #if canImport(Darwin)
    /// A word beside a number field of the editor in the form for the number (`day`, `days`), without the number.
    static func word(_ key: String, for count: Int, bundle: Bundle = .module, language: String? = nil) -> String {
        let locale = Locale(identifier: language ?? bundle.preferredLocalizations.first ?? "en")
        return String(format: bundle.localizedString(forKey: key, value: nil, table: nil), locale: locale, count)
    }
    #endif

    /// The last day of an `until` (`30 Jun 2027`, `30. 6. 2027`), in the language of the texts.
    private static func dateText(_ date: TaskDate, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let day = calendar.date(from: DateComponents(year: date.year, month: date.month, day: date.day))
        else { return date.description }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: day)
    }
}
