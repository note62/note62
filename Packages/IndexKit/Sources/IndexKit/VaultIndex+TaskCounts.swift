import Foundation
import GRDB
import TasksKit

/// The numbers next to the task views of the sidebar, counted by the index (docs/07, docs/09).
public struct IndexedTaskCounts: Sendable, Equatable {
    /// Open and in-progress tasks due today that are not overdue yet.
    public var today = 0
    /// Open and in-progress tasks due before today, or today at a time that has come.
    public var overdue = 0
    /// Tasks in state `[@]`, whatever their due date.
    public var inProgress = 0
    /// Open and in-progress tasks due after today and within ``TaskQuery/upcomingDays``.
    public var upcoming = 0
    /// The distinct due times of the tasks counted in ``today``, for the timer that moves them to overdue.
    public var dueTimesToday: [TaskTime] = []

    public init(
        today: Int = 0, overdue: Int = 0, inProgress: Int = 0, upcoming: Int = 0, dueTimesToday: [TaskTime] = []
    ) {
        self.today = today
        self.overdue = overdue
        self.inProgress = inProgress
        self.upcoming = upcoming
        self.dueTimesToday = dueTimesToday
    }
}

/// How many open and in-progress tasks carry a tag.
public struct IndexedTaskTagCount: Sendable, Hashable {
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

extension VaultIndex {
    /// Counts what the views `today`, `overdue`, `in-progress` and `upcoming` of ``tasks(_:context:)`` would hold,
    /// in SQL, without reading and parsing the tasks. The result is the same as evaluating those views with
    /// `TaskQuery.evaluate` (tested): `today` counts only the group of today, not the overdue ones.
    public func taskCounts(context: TaskViewContext, upcomingDays: Int = 14) async throws -> IndexedTaskCounts {
        let today = context.today.description
        // A window that reaches past the last day of the calendar has no end.
        let upcomingEnd = upcomingDays < 1 ? nil : context.today.adding(days: upcomingDays)?.description
        let overdue = """
            (due IS NOT NULL AND (substr(due, 1, 10) < :today
              OR (substr(due, 1, 10) = :today AND :now IS NOT NULL AND has_time != 0 AND substr(due, 12, 5) <= :now)))
            """
        // `substr(due, 1, 10)` is the date of `YYYY-MM-DD` and `YYYY-MM-DD HH:MM`; both forms sort as text.
        let sql = """
            SELECT
              coalesce(sum(status IN (' ', '@') AND due IS NOT NULL AND substr(due, 1, 10) = :today
                AND NOT \(overdue)), 0) AS today,
              coalesce(sum(status IN (' ', '@') AND \(overdue)), 0) AS overdue,
              coalesce(sum(status = '@'), 0) AS in_progress,
              coalesce(sum(status IN (' ', '@') AND :upcomingDays >= 1 AND due IS NOT NULL
                AND substr(due, 1, 10) > :today AND (:end IS NULL OR substr(due, 1, 10) <= :end)), 0) AS upcoming
            FROM tasks WHERE status IN (' ', '@')
            """
        let timesSQL = """
            SELECT DISTINCT substr(due, 12, 5) FROM tasks
            WHERE status IN (' ', '@') AND due IS NOT NULL AND substr(due, 1, 10) = :today AND has_time != 0
              AND NOT \(overdue)
            """
        let arguments: StatementArguments = [
            "today": today, "now": context.time?.description, "upcomingDays": upcomingDays, "end": upcomingEnd,
        ]
        return try await read { db in
            guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments) else { return IndexedTaskCounts() }
            let times = try String.fetchAll(db, sql: timesSQL, arguments: arguments).compactMap(Self.taskTime)
            return IndexedTaskCounts(
                today: row["today"], overdue: row["overdue"], inProgress: row["in_progress"],
                upcoming: row["upcoming"], dueTimesToday: times.sorted())
        }
    }

    /// The tags of the open and in-progress tasks with the number of tasks that carry each (a task counts once for
    /// a tag it repeats), in SQL. Same as counting `TaskItem.tags` of those tasks (tested). `excludingPathSuffix`
    /// leaves out the notes whose name ends with it, longer than the suffix itself and compared without regard to
    /// the case of ASCII letters (the names of locked notes, docs/16). Not sorted.
    public func taskTagCounts(excludingPathSuffix suffix: String? = nil) async throws -> [IndexedTaskTagCount] {
        let wanted = suffix.map { $0.lowercased() }
        let length = wanted?.count ?? 0
        let sql = """
            SELECT j.value AS tag, count(DISTINCT t.id) AS count
            FROM tasks t JOIN notes n ON n.id = t.note_id, json_each(t.tags) j
            WHERE t.status IN (' ', '@') AND j.type = 'text'
              AND (:suffix IS NULL OR NOT (lower(substr(n.path, -:length)) = :suffix
                AND length(n.path) > :length AND substr(n.path, -(:length + 1), 1) != '/'))
            GROUP BY j.value
            """
        let arguments: StatementArguments = ["suffix": wanted, "length": length]
        return try await read { db in
            try Row.fetchAll(db, sql: sql, arguments: arguments).map {
                IndexedTaskTagCount(name: $0["tag"], count: $0["count"])
            }
        }
    }

    private static func taskTime(_ text: String) -> TaskTime? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        return TaskTime(hour: hour, minute: minute)
    }
}
