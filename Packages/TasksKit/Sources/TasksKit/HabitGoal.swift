import Foundation

/// The goal of a habit, the value of the frontmatter key `habit` (#1052). Days are counted: twice in one day is
/// still one. A week starts on Monday, a month is the calendar month.
public enum HabitGoal: Sendable, Hashable {
    /// `every day`.
    case daily
    /// `every mon,wed,fri` or `every weekday`: each of these days, Monday first.
    case weekdays([TaskWeekday])
    /// `3x week`; `every week` is once.
    case perWeek(Int)
    /// `10x month`.
    case perMonth(Int)
    /// A value that cannot be read, kept as written: the habit is shown with a hint.
    case unreadable(String)

    /// The words for `every` are those of recurring tasks (docs/07); suffixes like `after done` are no goal.
    public init(_ text: String) {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        self = HabitGoal.times(words) ?? HabitGoal.every(words) ?? .unreadable(text)
    }

    /// The value of the key as the app writes it; ``init(_:)`` reads it back as the same goal.
    public var text: String {
        switch self {
        case .daily: "every day"
        case .weekdays(let days): "every " + days.map(\.rawValue).joined(separator: ",")
        case .perWeek(1): "every week"
        case .perWeek(let count): "\(count)x week"
        case .perMonth(let count): "\(count)x month"
        case .unreadable(let text): text
        }
    }

    /// The goal of the note, nil when its frontmatter has no key `habit` (the note is no habit).
    public static func of(note: String) -> HabitGoal? {
        let lines = splitLines(note)
        let length = frontmatterLength(of: lines)
        guard length > 2 else { return nil }
        var found: HabitGoal?
        for number in 1..<(length - 1) {
            let line = String(String.UnicodeScalarView(lines[number].content))
            guard let rest = valueOfKey(line) else { continue }
            found = HabitGoal(yamlScalar(rest))
        }
        return found
    }

    /// What follows `habit:` on a line of the top level, the key with or without quotes.
    private static func valueOfKey(_ line: String) -> Substring? {
        for key in ["habit", "\"habit\"", "'habit'"] where line.hasPrefix(key) {
            let after = line.dropFirst(key.count).drop(while: \.isWhitespace)
            guard after.first == ":" else { return nil }
            let value = after.dropFirst()
            // YAML needs a space after the colon of a key.
            return value.isEmpty || value.first?.isWhitespace == true ? value : nil
        }
        return nil
    }

    /// The text of a one-line value: without quotes, or without a comment behind it.
    private static func yamlScalar(_ value: Substring) -> String {
        let text = value.trimmingCharacters(in: .whitespaces)
        if let quote = text.first, quote == "\"" || quote == "'" {
            let inside = text.dropFirst()
            if let end = inside.firstIndex(of: quote) { return String(inside[..<end]) }
        }
        if text.hasPrefix("#") { return "" }
        let comment = text.range(of: " #") ?? text.range(of: "\t#")
        return comment.map { String(text[..<$0.lowerBound]).trimmingCharacters(in: .whitespaces) } ?? text
    }

    private static func times(_ words: String) -> HabitGoal? {
        let parts = words.split(separator: " ")
        guard parts.count == 2, parts[0].hasSuffix("x") else { return nil }
        let number = parts[0].dropLast()
        guard number.allSatisfy({ $0.isASCII && $0.isNumber }), let count = Int(number) else { return nil }
        switch parts[1] {
        case "week" where (1...7).contains(count): return .perWeek(count)
        case "month" where (1...31).contains(count): return .perMonth(count)
        default: return nil
        }
    }

    private static func every(_ words: String) -> HabitGoal? {
        let scalars = Array(words.unicodeScalars)
        let tokens = scanTokens(scalars, from: 0, to: scalars.count)
        // The recurrence has to be the whole value.
        guard let recurrence = tokens.recurrence, tokens.recurrenceRange == 0..<scalars.count,
            !recurrence.afterDone, recurrence.end == nil
        else { return nil }
        switch recurrence.rule {
        case .interval(1, .day): return .daily
        case .interval(1, .week): return .perWeek(1)
        case .weekdays(let days, 1): return .weekdays(TaskWeekday.allCases.filter(days.contains))
        case .workdays: return .weekdays([.mon, .tue, .wed, .thu, .fri])
        default: return nil
        }
    }
}
