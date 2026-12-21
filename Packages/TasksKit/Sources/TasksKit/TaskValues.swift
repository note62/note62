import Foundation

/// State of a task, written as the character between the brackets (`[ ]`, `[@]`, `[x]`, `[-]`, `[~]`).
public enum TaskState: Sendable, Hashable, CaseIterable {
    case open
    case inProgress
    case done
    case cancelled
    case postponed

    /// The canonical marker character written when the app changes the state.
    public var marker: Character {
        switch self {
        case .open: " "
        case .inProgress: "@"
        case .done: "x"
        case .cancelled: "-"
        case .postponed: "~"
        }
    }

    init?(marker: Unicode.Scalar) {
        switch marker {
        case " ": self = .open
        case "@": self = .inProgress
        case "x", "X": self = .done
        case "-": self = .cancelled
        case "~": self = .postponed
        default: return nil
        }
    }
}

/// A calendar date without a time zone (`YYYY-MM-DD`). Independent of the machine's time zone.
public struct TaskDate: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Returns nil for dates that do not exist (`2026-02-30`, month 13, year outside 1...9999).
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month) else { return nil }
        guard day >= 1, day <= TaskDate.daysInMonth(year: year, month: month) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// The calendar date of `date` in `timeZone` (Gregorian calendar).
    public init?(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// Parses exactly `YYYY-MM-DD`.
    public init?(_ string: String) {
        let scalars = Array(string.unicodeScalars)
        guard scalars.count == 10, let parsed = TaskDate.parse(scalars, at: 0) else { return nil }
        self = parsed
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    public static func < (lhs: TaskDate, rhs: TaskDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// `YYYY-MM-DD`.
    public var description: String {
        "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }

    /// Parses ten scalars `YYYY-MM-DD` at `index`; nil when malformed or not a real date.
    static func parse(_ s: [Unicode.Scalar], at index: Int) -> TaskDate? {
        guard index >= 0, index + 10 <= s.count,
            s[index + 4] == "-", s[index + 7] == "-",
            let year = digits(s, index, 4), let month = digits(s, index + 5, 2), let day = digits(s, index + 8, 2)
        else { return nil }
        return TaskDate(year: year, month: month, day: day)
    }
}

/// A wall-clock time without a time zone (`HH:MM`).
public struct TaskTime: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let hour: Int
    public let minute: Int

    public init?(hour: Int, minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.hour = hour
        self.minute = minute
    }

    public static func < (lhs: TaskTime, rhs: TaskTime) -> Bool {
        (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
    }

    /// Always `HH:MM` with a leading zero, the form the app writes.
    public var description: String { "\(pad(hour, 2)):\(pad(minute, 2))" }
}

/// Due date with an optional time (`@YYYY-MM-DD [HH:MM]`).
public struct TaskDue: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let date: TaskDate
    public let time: TaskTime?

    public init(date: TaskDate, time: TaskTime? = nil) {
        self.date = date
        self.time = time
    }

    /// A due date without a time sorts before any time on the same day.
    public static func < (lhs: TaskDue, rhs: TaskDue) -> Bool {
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        switch (lhs.time, rhs.time) {
        case (nil, .some): return true
        case (.some(let left), .some(let right)): return left < right
        default: return false
        }
    }

    /// The token as written by the app, e.g. `@2026-12-11 09:30`.
    public var description: String {
        "@\(date)" + (time.map { " \($0)" } ?? "")
    }
}

/// Priority written as `!`, `!!` or `!!!`.
public enum TaskPriority: Int, Sendable, Hashable, Comparable, CaseIterable {
    case low = 1
    case medium = 2
    case high = 3

    public static func < (lhs: TaskPriority, rhs: TaskPriority) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The token text (`!`, `!!`, `!!!`).
    public var token: String { String(repeating: "!", count: rawValue) }
}

public enum TaskWeekday: String, Sendable, Hashable, CaseIterable {
    case mon, tue, wed, thu, fri, sat, sun

    init?(name: String) {
        let lower = name.lowercased()
        let names: [(String, TaskWeekday)] = [
            ("monday", .mon), ("tuesday", .tue), ("wednesday", .wed), ("thursday", .thu),
            ("friday", .fri), ("saturday", .sat), ("sunday", .sun),
        ]
        if let found = TaskWeekday(rawValue: lower) {
            self = found
        } else if let found = names.first(where: { $0.0 == lower }) {
            self = found.1
        } else {
            return nil
        }
    }
}

/// Recurrence token (docs/07): a rule (`every [N] day|week|month|year[s]`, `every mon,thu`,
/// `every 2 weeks on mon,thu`, `every weekday`), then optionally `after done` and an end (`until YYYY-MM-DD` or
/// `<N>x`). The next occurrence is computed by `nextOccurrence(after:notBefore:)`, completing a task in a note by
/// `TaskItem.completeRecurring`.
public struct TaskRecurrence: Sendable, Hashable {
    public enum Unit: String, Sendable, Hashable, CaseIterable {
        case day, week, month, year
    }

    /// Which days the series falls on.
    public enum Rule: Sendable, Hashable {
        /// `every [N] day|week|month|year[s]`.
        case interval(count: Int, unit: Unit)
        /// `every mon,thu` (`weeks` 1) or `every 2 weeks on mon,thu`: the listed days of every `weeks`-th week.
        case weekdays([TaskWeekday], weeks: Int)
        /// `every weekday`: Monday to Friday.
        case workdays
    }

    /// When the series stops.
    public enum End: Sendable, Hashable {
        /// `until YYYY-MM-DD`: no occurrence after this date.
        case until(TaskDate)
        /// `<N>x`: occurrences left, this one included.
        case count(Int)
    }

    public var rule: Rule
    /// `after done`: the next date is counted from the day of completion, not from the due date.
    public var afterDone: Bool
    public var end: End?

    public init(_ rule: Rule, afterDone: Bool = false, end: End? = nil) {
        self.rule = rule
        self.afterDone = afterDone
        self.end = end
    }

    /// `every [N] day|week|month|year[s]`.
    public static func interval(count: Int, unit: Unit) -> TaskRecurrence {
        TaskRecurrence(.interval(count: count, unit: unit))
    }

    /// `every mon,thu`, or `every N weeks on mon,thu` for `weeks` above 1.
    public static func weekdays(_ days: [TaskWeekday], weeks: Int = 1) -> TaskRecurrence {
        TaskRecurrence(.weekdays(days, weeks: weeks))
    }

    /// The token as written by the app: `every week`, `every 2 weeks`, `every mon,thu`,
    /// `every 2 weeks on mon,thu`, `every weekday`, then ` after done`, ` until 2027-06-30` or ` 10x`.
    public var token: String {
        var result: String
        switch rule {
        case .interval(let count, let unit):
            result = count == 1 ? "every \(unit.rawValue)" : "every \(count) \(unit.rawValue)s"
        case .weekdays(let days, let weeks):
            let list = days.map(\.rawValue).joined(separator: ",")
            result = weeks == 1 ? "every " + list : "every \(weeks) weeks on " + list
        case .workdays:
            result = "every weekday"
        }
        if afterDone { result += " after done" }
        switch end {
        case .until(let date)?: result += " until \(date)"
        case .count(let count)?: result += " \(count)x"
        case nil: break
        }
        return result
    }
}

/// A line of text that belongs to a task (an indented list item without a checkbox).
public struct TaskAttachedLine: Sendable, Hashable {
    /// 0-based line number in the note.
    public let lineNumber: Int
    /// The raw line without its line ending.
    public let text: String
}

func pad(_ value: Int, _ width: Int) -> String {
    let s = String(value)
    return String(repeating: "0", count: max(0, width - s.count)) + s
}

/// Value of `count` ASCII digits at `index`, or nil.
func digits(_ s: [Unicode.Scalar], _ index: Int, _ count: Int) -> Int? {
    guard index >= 0, count >= 0, index + count <= s.count else { return nil }
    var value = 0
    for scalar in s[index..<(index + count)] {
        guard scalar.value >= 48, scalar.value <= 57 else { return nil }
        value = value * 10 + Int(scalar.value - 48)
    }
    return value
}
