import Foundation
import TasksKit

/// One cell of the month grid of the date popover.
public struct MonthGridDay: Equatable, Sendable {
    public var date: TaskDate
    /// Whether the day belongs to the shown month (the others are the ends of the neighbouring months).
    public var inMonth: Bool
    public var isWeekend: Bool
}

/// The month the date popover shows as a grid of whole weeks (always six rows, so the popover keeps its height).
public enum MonthGrid {
    /// The weekdays in the order of the columns, starting with `firstWeekday` (the `Calendar` numbering: 1 is Sunday).
    public static func weekdays(firstWeekday: Int) -> [TaskWeekday] {
        let order: [TaskWeekday] = [.sun, .mon, .tue, .wed, .thu, .fri, .sat]
        let start = ((firstWeekday - 1) % 7 + 7) % 7
        return Array(order[start...] + order[..<start])
    }

    /// Six weeks of seven days that contain the month of `month`.
    public static func weeks(of month: TaskDate, firstWeekday: Int) -> [[MonthGridDay]] {
        guard let first = TaskDate(year: month.year, month: month.month, day: 1) else { return [] }
        let columns = weekdays(firstWeekday: firstWeekday)
        let lead = columns.firstIndex(of: first.weekday) ?? 0
        guard let start = first.adding(days: -lead) else { return [] }
        return (0..<6).map { week in
            (0..<7).compactMap { column in
                guard let date = start.adding(days: week * 7 + column) else { return nil }
                return MonthGridDay(
                    date: date, inMonth: date.month == month.month && date.year == month.year,
                    isWeekend: date.weekday == .sat || date.weekday == .sun)
            }
        }
    }
}
