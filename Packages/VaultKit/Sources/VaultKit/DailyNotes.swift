import Foundation

/// Dates in the names and the texts of notes: always the Gregorian calendar in the time zone of the user,
/// whatever calendar dates are shown in.
public enum NoteDates {
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// Writes `date` by `pattern`. Tokens: `YYYY` `YY` `MM` `M` `DD` `D` `HH` `H` `mm` `ss`; text in square
    /// brackets is kept as it is (`[at] HH`), every other character too.
    public static func format(_ pattern: String, date: Date, calendar: Calendar = NoteDates.calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func number(_ value: Int?, _ width: Int) -> String {
            let text = String(abs(value ?? 0))
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        var result = ""
        for token in tokens(of: pattern) {
            switch token {
            case .literal(let text):
                result += text
            case .field(let name):
                switch name {
                case "YYYY": result += number(parts.year, 4)
                case "YY": result += number((parts.year ?? 0) % 100, 2)
                case "MM": result += number(parts.month, 2)
                case "M": result += number(parts.month, 1)
                case "DD": result += number(parts.day, 2)
                case "D": result += number(parts.day, 1)
                case "HH": result += number(parts.hour, 2)
                case "H": result += number(parts.hour, 1)
                case "mm": result += number(parts.minute, 2)
                default: result += number(parts.second, 2)  // ss
                }
            }
        }
        return result
    }

    enum Token: Equatable {
        case literal(String)
        case field(String)
    }

    private static let fields = ["YYYY", "YY", "MM", "M", "DD", "D", "HH", "H", "mm", "ss"]

    static func tokens(of pattern: String) -> [Token] {
        var result: [Token] = []
        var literal = ""
        var rest = Substring(pattern)
        func flush() {
            if !literal.isEmpty { result.append(.literal(literal)) }
            literal = ""
        }
        while let first = rest.first {
            if first == "[", let close = rest.firstIndex(of: "]") {
                literal += rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
            } else if let field = fields.first(where: { rest.hasPrefix($0) }) {
                flush()
                result.append(.field(field))
                rest = rest.dropFirst(field.count)
            } else {
                literal.append(first)
                rest = rest.dropFirst()
            }
        }
        flush()
        return result
    }
}

/// Where the daily note of a day lives and which day a daily note belongs to.
public enum DailyNote {
    /// Vault path of the daily note of `date`: `<folder>/<formatted date>.md`.
    public static func path(
        for date: Date, settings: VaultSettings, calendar: Calendar = NoteDates.calendar
    ) -> String {
        let name = NoteDates.format(settings.dailyFormat, date: date, calendar: calendar)
        return VaultPath.join(settings.dailyFolder, name + ".md")
    }

    /// The title of the daily note of `date` (its name without folder and extension).
    public static func title(
        for date: Date, settings: VaultSettings, calendar: Calendar = NoteDates.calendar
    ) -> String {
        VaultPath.name(of: NoteDates.format(settings.dailyFormat, date: date, calendar: calendar))
    }

    /// The day (noon, so that no time zone change moves it) a note at `path` is the daily note of; `nil` when
    /// the path is not below the daily folder or its name does not follow the format (the format must hold
    /// the year, the month and the day).
    public static func date(
        forPath path: String, settings: VaultSettings, calendar: Calendar = NoteDates.calendar
    ) -> Date? {
        // A locked daily note (`2026-12-11.md.n62lock`) is the note of its day too.
        var path = path
        if path.lowercased().hasSuffix(Vault.lockedSuffix) { path = String(path.dropLast(Vault.lockedSuffix.count)) }
        guard VaultPath.isDescendant(path, of: settings.dailyFolder), path.lowercased().hasSuffix(".md") else {
            return nil
        }
        let folder = VaultPath.components(settings.dailyFolder).count
        let relative = VaultPath.components(path).dropFirst(folder).joined(separator: "/").dropLast(3)
        let (pattern, order) = namePattern(for: settings.dailyFormat)
        let text = String(relative)
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        var year: Int?
        var month: Int?
        var day: Int?
        for (index, name) in order.enumerated() {
            guard let range = Range(match.range(at: index + 1), in: text), let value = Int(text[range]) else {
                return nil
            }
            switch name {
            case "YYYY": year = value
            case "YY": year = 2000 + value
            case "MM", "M": month = value
            default: day = value
            }
        }
        guard let year, let month, let day else { return nil }
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else {
            return nil
        }
        // 2026-02-31 would roll over to March: it is not a day
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        return date
    }

    /// The regular expression a name made by `format` matches, and the date fields its groups hold, in order.
    private static func namePattern(for format: String) -> (pattern: String, groups: [String]) {
        var pattern = "^"
        var groups: [String] = []
        for token in NoteDates.tokens(of: format) {
            switch token {
            case .literal(let text):
                pattern += NSRegularExpression.escapedPattern(for: text)
            case .field(let name) where ["YYYY", "YY", "MM", "DD"].contains(name):
                pattern += "(\\d{\(name.count)})"
                groups.append(name)
            case .field(let name) where ["M", "D"].contains(name):
                pattern += "(\\d{1,2})"
                groups.append(name)
            case .field(let name):
                pattern += "\\d{\(name.count)}"
            }
        }
        return (pattern + "$", groups)
    }

    /// The day `days` away from `date` (negative: earlier), at noon.
    public static func day(_ days: Int, from date: Date, calendar: Calendar = NoteDates.calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        let shifted = calendar.date(byAdding: .day, value: days, to: start) ?? start
        return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: shifted) ?? shifted
    }
}
