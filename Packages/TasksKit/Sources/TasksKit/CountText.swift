import Foundation

// Counts and ratios in the UI as the person reads them: the grouping separator and the digits of the locale
// (`1,000` for en_US, `1 000` with a no-break space for cs_CZ). The locale is a parameter so that tests do not depend
// on the machine. Line numbers of the editor are not counts and stay fixed.

/// Counts and ratios (`3/12`, `2 / 5`) written by the locale.
public enum CountText {
    /// The number with the grouping separator of the locale.
    public static func number(_ value: Int, locale: Locale = .current) -> String {
        value.formatted(.number.locale(locale))
    }

    /// Two numbers as a ratio without spaces (`3/12`), like the completed subtasks of a task.
    public static func ratio(_ part: Int, of whole: Int, locale: Locale = .current) -> String {
        "\(number(part, locale: locale))/\(number(whole, locale: locale))"
    }

    /// A count with the limit it is measured against (`1,500 / 2,000`), or the count alone without a limit.
    public static func limited(_ count: Int, limit: Int?, locale: Locale = .current) -> String {
        guard let limit else { return number(count, locale: locale) }
        return "\(number(count, locale: locale)) / \(number(limit, locale: locale))"
    }
}
