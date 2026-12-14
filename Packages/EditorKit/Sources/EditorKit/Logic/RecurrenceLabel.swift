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
        switch recurrence {
        case .interval(let count, let unit):
            if count == 1 {
                return bundle.localizedString(forKey: "date.repeat.\(unit.rawValue)", value: nil, table: nil)
            }
            #if canImport(Darwin)
            let format = bundle.localizedString(
                forKey: "recurrence.interval.\(unit.rawValue)", value: nil, table: nil)
            // The plural form follows the language the strings were taken from.
            let locale = Locale(identifier: language ?? bundle.preferredLocalizations.first ?? "en")
            return String(format: format, locale: locale, count)
            #else
            // Foundation outside Apple platforms has no plural rules (`.stringsdict`): the token of the file.
            return recurrence.token
            #endif
        case .weekdays(let days):
            let names = days.map {
                bundle.localizedString(forKey: "recurrence.weekday.\($0.rawValue)", value: nil, table: nil)
            }
            let format = bundle.localizedString(forKey: "recurrence.weekdays", value: nil, table: nil)
            return String(format: format, names.joined(separator: ", "))
        }
    }
}
