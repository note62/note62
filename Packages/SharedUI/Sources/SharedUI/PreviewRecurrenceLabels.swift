import EditorKit
import Foundation
import PreviewKit
import TasksKit

/// The words of a repeat (`every 2 weeks`) for the page, from the same resources as the editor (`RecurrenceLabel`),
/// so that the preview says "Každé 2 týdny" where the token is written. The page picks the plural form with
/// `Intl.PluralRules` and fills in the number, so each form is handed over as a template with `%d`.
enum PreviewRecurrenceLabels {
    /// A number for every plural form that a language can have; the text it gives is taken as the template of the form
    /// (a language that does not have the form gives the text of another one, which the page does not ask for).
    private static let samples: [(form: String, count: Int)] = [
        ("zero", 0), ("one", 21), ("two", 2), ("few", 3), ("many", 11), ("other", 100),
    ]

    static func labels() -> [String: String] {
        // The templates are in the language of the app, which may not be the locale of the dates (`labels["locale"]`):
        // the page picks the plural form by this one.
        var labels: [String: String] = ["repeatLocale": RecurrenceLabel.language]
        for unit in TaskRecurrence.Unit.allCases {
            labels["repeat.\(unit.rawValue)"] = RecurrenceLabel.text(for: .interval(count: 1, unit: unit))
            for (form, count) in samples {
                let text = RecurrenceLabel.text(for: .interval(count: count, unit: unit))
                labels["repeat.\(unit.rawValue).\(form)"] = text.replacingOccurrences(of: String(count), with: "%d")
            }
        }
        for day in TaskWeekday.allCases {
            labels["repeat.weekday.\(day.rawValue)"] = RecurrenceLabel.weekdayName(day)
        }
        // The names of days in the list are replaced by `%@`: one day gives the format of the whole text.
        let name = RecurrenceLabel.weekdayName(.mon)
        labels["repeat.weekdays"] = RecurrenceLabel.text(for: .weekdays([.mon])).replacingOccurrences(
            of: name, with: "%@")
        return labels
    }
}

extension PreviewEnvironment {
    /// The strings the page shows itself (`PreviewLabels`) with the words of a repeat.
    static func hostLabels() -> [String: String] {
        PreviewLabels.localized().merging(PreviewRecurrenceLabels.labels()) { _, new in new }
    }
}
