import Foundation

/// What the badge of the app icon shows from a day on (docs/07): the number after the midnight that starts `date`.
public struct TaskBadgeDay: Sendable, Hashable {
    public var date: TaskDate
    public var count: Int

    public init(date: TaskDate, count: Int) {
        self.date = date
        self.count = count
    }
}

/// How the number of ``TaskDockBadge`` grows on the coming days while nothing changes the tasks: a task becomes due
/// at the midnight of its date and stays counted. So an app that does not run can schedule the numbers in advance.
public enum TaskBadgeForecast {
    /// The days after `today` on which the number changes, the nearest `limit` of them, in order.
    /// - Parameters:
    ///   - count: the number today (``TaskDockBadge``).
    ///   - upcoming: the due dates of the open and in-progress tasks, one for each task; dates that are not after
    ///     `today` are ignored (they are in `count` already).
    public static func days(count: Int, upcoming: [TaskDate], today: TaskDate, limit: Int) -> [TaskBadgeDay] {
        guard limit > 0 else { return [] }
        var added: [TaskDate: Int] = [:]
        for date in upcoming where date > today { added[date, default: 0] += 1 }
        var total = count
        return added.keys.sorted().prefix(limit).map { date in
            total += added[date] ?? 0
            return TaskBadgeDay(date: date, count: total)
        }
    }
}
