import Foundation
import TasksKit

/// The recurrence of a task as it is shown to the person (`Every week`, `Každé 2 týdny`, `Every week: Mon, Thu`),
/// from the localization resources. What is written in the file stays the token (`TaskRecurrence.token`), which is
/// syntax and is not translated (docs/07).
public enum RecurrenceLabel {
    public static func text(for recurrence: TaskRecurrence) -> String { text(for: recurrence, bundle: .module) }

    static func text(for recurrence: TaskRecurrence, bundle: Bundle) -> String {
        switch recurrence {
        case .interval(let count, let unit):
            if count == 1 {
                return bundle.localizedString(forKey: "date.repeat.\(unit.rawValue)", value: nil, table: nil)
            }
            let format = bundle.localizedString(forKey: "recurrence.interval.\(unit.rawValue)", value: nil, table: nil)
            // The plural form follows the language the strings were taken from.
            return String(
                format: format, locale: Locale(identifier: bundle.preferredLocalizations.first ?? "en"), count)
        case .weekdays(let days):
            let names = days.map {
                bundle.localizedString(forKey: "recurrence.weekday.\($0.rawValue)", value: nil, table: nil)
            }
            let format = bundle.localizedString(forKey: "recurrence.weekdays", value: nil, table: nil)
            return String(format: format, names.joined(separator: ", "))
        }
    }
}
