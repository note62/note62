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
    /// Tasks in state `[~]`, whatever their due date.
    public var postponed = 0
    /// Open tasks (state `[ ]`) without a due date.
    public var noDate = 0
    /// Tasks in state `[x]` whose `done:` date lies in the look back of the done view (`doneDays`).
    public var done = 0
    /// Every open and in-progress task, whatever its date: what the view by area shows.
    public var byArea = 0
    /// Open and in-progress tasks that have a priority: what the view by priority shows.
    public var byPriority = 0
    /// Open and in-progress tasks with the highest priority (`!!!`).
    public var highPriority = 0
    /// The distinct due times of the tasks counted in ``today``, for the timer that moves them to overdue.
    public var dueTimesToday: [TaskTime] = []

    public init(
        today: Int = 0, overdue: Int = 0, inProgress: Int = 0, upcoming: Int = 0, noDate: Int = 0, done: Int = 0,
        byArea: Int = 0, byPriority: Int = 0, highPriority: Int = 0, dueTimesToday: [TaskTime] = [],
        postponed: Int = 0
    ) {
        self.today = today
        self.overdue = overdue
        self.inProgress = inProgress
        self.upcoming = upcoming
        self.noDate = noDate
        self.done = done
        self.byArea = byArea
        self.byPriority = byPriority
        self.highPriority = highPriority
        self.dueTimesToday = dueTimesToday
        self.postponed = postponed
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
    /// Counts what the views `today`, `overdue`, `in-progress`, `upcoming`, `no-date`, `postponed` and `done` of
    /// ``tasks(_:context:)`` would hold, and the open tasks of the view by area, in SQL, without reading and parsing
    /// the tasks. The result is the same as evaluating those views with `TaskQuery.evaluate` (tested): `today`
    /// counts only the group of today, not the overdue ones. `doneDays` is the look back of the done view (the
    /// view starts with 7).
    public func taskCounts(
        context: TaskViewContext, upcomingDays: Int = 14, doneDays: Int = 7
    ) async throws -> IndexedTaskCounts {
        let today = context.today.description
        // A window that reaches past the last day of the calendar has no end.
        let upcomingEnd = upcomingDays < 1 ? nil : context.today.adding(days: upcomingDays)?.description
        // The first day of the done window; a window that reaches past the first day of the calendar has no start.
        let doneStart = doneDays < 1 ? nil : context.today.adding(days: 1 - doneDays)?.description
        // The tasks of the archive and of the trash are not counted (see `overviewConditions`); the conditions are
        // positional, the rest of the statement uses names.
        let (scopeConditions, scopeArguments) = overviewConditions()
        let scope = scopeConditions.joined(separator: " AND ")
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
                AND substr(due, 1, 10) > :today AND (:end IS NULL OR substr(due, 1, 10) <= :end)), 0) AS upcoming,
              coalesce(sum(status = '~'), 0) AS postponed,
              coalesce(sum(status = ' ' AND due IS NULL), 0) AS no_date,
              coalesce(sum(status = 'x' AND :doneDays >= 1 AND done_date IS NOT NULL
                AND (:doneStart IS NULL OR done_date >= :doneStart)), 0) AS done,
              coalesce(sum(status IN (' ', '@')), 0) AS by_area,
              coalesce(sum(status IN (' ', '@') AND priority IS NOT NULL), 0) AS by_priority,
              coalesce(sum(status IN (' ', '@') AND priority = \(TaskPriority.high.rawValue)), 0) AS high_priority
            FROM tasks t JOIN notes n ON n.id = t.note_id
            WHERE status IN (' ', '@', 'x', '~') AND \(scope)
            """
        let timesSQL = """
            SELECT DISTINCT substr(due, 12, 5) FROM tasks t JOIN notes n ON n.id = t.note_id
            WHERE status IN (' ', '@') AND due IS NOT NULL AND substr(due, 1, 10) = :today AND has_time != 0
              AND NOT \(overdue) AND \(scope)
            """
        var named: StatementArguments = [
            "today": today, "now": context.time?.description, "upcomingDays": upcomingDays, "end": upcomingEnd,
            "doneDays": doneDays, "doneStart": doneStart,
        ]
        named += scopeArguments
        let arguments = named
        return try await read { db in
            guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments) else { return IndexedTaskCounts() }
            let times = try String.fetchAll(db, sql: timesSQL, arguments: arguments).compactMap(Self.taskTime)
            return IndexedTaskCounts(
                today: row["today"], overdue: row["overdue"], inProgress: row["in_progress"],
                upcoming: row["upcoming"], noDate: row["no_date"], done: row["done"], byArea: row["by_area"],
                byPriority: row["by_priority"], highPriority: row["high_priority"],
                dueTimesToday: times.sorted(), postponed: row["postponed"])
        }
    }

    /// The tags of the open and in-progress tasks with the number of tasks that carry each (a task counts once for
    /// a tag it repeats), in SQL. Same as counting `TaskItem.tags` of those tasks by `TagKey` (tested). `excludingPathSuffix`
    /// leaves out the notes whose name ends with it, longer than the suffix itself and compared without regard to
    /// the case of ASCII letters (the names of locked notes, docs/16). Not sorted.
    public func taskTagCounts(excludingPathSuffix suffix: String? = nil) async throws -> [IndexedTaskTagCount] {
        let (scopeConditions, scopeArguments) = overviewConditions()
        let scope = scopeConditions.joined(separator: " AND ")
        let wanted = suffix.map { $0.lowercased() }
        let length = wanted?.count ?? 0
        let sql = """
            SELECT DISTINCT t.id AS id, j.value AS tag
            FROM tasks t JOIN notes n ON n.id = t.note_id, json_each(t.tags) j
            WHERE t.status IN (' ', '@') AND j.type = 'text' AND \(scope)
              AND (:suffix IS NULL OR NOT (lower(substr(n.path, -:length)) = :suffix
                AND length(n.path) > :length AND substr(n.path, -(:length + 1), 1) != '/'))
            """
        var named: StatementArguments = ["suffix": wanted, "length": length]
        named += scopeArguments
        let arguments = named
        let pairs = try await read { db in
            try Row.fetchAll(db, sql: sql, arguments: arguments).map { ($0["id"] as Int64, $0["tag"] as String) }
        }
        // SQLite folds the case of ASCII letters only, so the tags are joined here by `TagKey`; a task that has the
        // tag in two spellings counts once. The name is the spelling of most tasks (the first by name on a tie).
        var tasks: [String: Set<Int64>] = [:]
        var spellings: [String: [String: Int]] = [:]
        for (id, name) in pairs {
            let key = TagKey.of(name)
            tasks[key, default: []].insert(id)
            spellings[key, default: [:]][name, default: 0] += 1
        }
        return tasks.map { key, ids in
            let name = spellings[key]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? key
            return IndexedTaskTagCount(name: name, count: ids.count)
        }
    }

    private static func taskTime(_ text: String) -> TaskTime? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        return TaskTime(hour: hour, minute: minute)
    }
}
