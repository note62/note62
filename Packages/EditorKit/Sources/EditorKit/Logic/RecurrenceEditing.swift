import Foundation
import TasksKit

/// The quick choices of the Repeat row of the date picker (docs/07, "Výběr data a času v editoru").
public enum RecurrenceQuickChoice: CaseIterable, Sendable {
    case none
    case daily
    case weekdays
    case weekly
    case monthly
    case yearly
    case custom

    /// The recurrence the choice writes; `custom` has none of its own (the editor builds it).
    public var recurrence: TaskRecurrence? {
        switch self {
        case .none, .custom: nil
        case .daily: .interval(count: 1, unit: .day)
        case .weekdays: TaskRecurrence(.workdays)
        case .weekly: .interval(count: 1, unit: .week)
        case .monthly: .interval(count: 1, unit: .month)
        case .yearly: .interval(count: 1, unit: .year)
        }
    }

    /// The choice that shows `recurrence`: a quick one when it is exactly that, else `custom`.
    public static func choice(for recurrence: TaskRecurrence?) -> RecurrenceQuickChoice {
        guard let recurrence else { return .none }
        return allCases.first { $0 != .none && $0 != .custom && $0.recurrence == recurrence } ?? .custom
    }
}

/// The state of the custom recurrence editor: interval and unit, the days of the week, the start (due date or
/// completion) and the end. `recurrence` turns it back into the token of `TasksKit`; a recurrence read by
/// `init(_:start:)` and not changed comes back exactly as it was (the order of the days, `every weekday`).
public struct RecurrenceDraft: Equatable, Sendable {
    public enum EndKind: CaseIterable, Sendable {
        case never
        case onDate
        case afterCount
    }

    public var interval: Int
    public var unit: TaskRecurrence.Unit
    /// The days of a weekly recurrence; empty means "the day of the due date" (`every N weeks`).
    public var weekdays: Set<TaskWeekday>
    public var afterDone: Bool
    public var endKind: EndKind
    public var endDate: TaskDate
    public var endCount: Int
    /// The recurrence the draft was read from, so an unchanged rule keeps its written form.
    private var original: TaskRecurrence?

    /// A draft of `recurrence`, or of `every week` when there is none. `start` (the due date) gives the default
    /// last day of an end by date, three months later.
    public init(_ recurrence: TaskRecurrence?, start: TaskDate) {
        original = recurrence
        interval = 1
        unit = .week
        weekdays = []
        afterDone = recurrence?.afterDone ?? false
        endKind = .never
        endDate = start.adding(months: 3) ?? start
        endCount = 10
        switch recurrence?.rule {
        case .interval(let count, let unit)?:
            interval = count
            self.unit = unit
        case .weekdays(let days, let weeks)?:
            interval = weeks
            weekdays = Set(days)
        case .workdays?:
            weekdays = Self.workdays
        case nil:
            break
        }
        switch recurrence?.end {
        case .until(let date)?:
            endKind = .onDate
            endDate = date
        case .count(let left)?:
            endKind = .afterCount
            endCount = left
        case nil:
            break
        }
    }

    static let workdays: Set<TaskWeekday> = [.mon, .tue, .wed, .thu, .fri]

    /// The numbers the grammar takes for an interval and a count (1 to 4 digits, at least 1).
    public static let numberRange = 1...9999

    /// The recurrence the draft stands for; nil while a number is out of `numberRange`.
    public var recurrence: TaskRecurrence? {
        guard Self.numberRange.contains(interval), endKind != .afterCount || Self.numberRange.contains(endCount)
        else { return nil }
        let rule: TaskRecurrence.Rule
        if unit == .week, !weekdays.isEmpty {
            rule = weekdayRule
        } else {
            rule = .interval(count: interval, unit: unit)
        }
        let end: TaskRecurrence.End? =
            switch endKind {
            case .never: nil
            case .onDate: .until(endDate)
            case .afterCount: .count(endCount)
            }
        return TaskRecurrence(rule, afterDone: afterDone, end: end)
    }

    /// The days in the order they were written when they are the same days, else Monday to Sunday.
    private var weekdayRule: TaskRecurrence.Rule {
        switch original?.rule {
        case .workdays? where interval == 1 && weekdays == Self.workdays:
            return .workdays
        case .weekdays(let days, _)? where Set(days) == weekdays:
            return .weekdays(days, weeks: interval)
        default:
            return .weekdays(TaskWeekday.allCases.filter { weekdays.contains($0) }, weeks: interval)
        }
    }

    /// Turns a day of the week on or off.
    public mutating func toggle(_ day: TaskWeekday) {
        if weekdays.contains(day) { weekdays.remove(day) } else { weekdays.insert(day) }
    }
}

extension TaskRecurrence {
    /// The next `limit` due dates after `due` as completing each occurrence on its due date gives them (the engine
    /// of `TaskItem.nextDue`): fewer when the series ends (`until`, `<N>x`).
    public func preview(after due: TaskDate, limit: Int = 3) -> [TaskDate] {
        guard limit >= 1 else { return [] }
        var result: [TaskDate] = []
        var base = due
        for index in 1...limit {
            guard let next = nextOccurrence(after: base, notBefore: base), allows(index, at: next) else { break }
            result.append(next)
            base = next
        }
        return result
    }
}
