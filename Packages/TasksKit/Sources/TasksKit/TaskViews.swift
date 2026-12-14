import Foundation

/// A task together with the note it comes from.
public struct TaskEntry: Sendable, Hashable {
    /// Path of the note in the vault, relative to the vault root, with `/` as the separator.
    public var notePath: String
    public var task: TaskItem

    public init(notePath: String, task: TaskItem) {
        self.notePath = notePath
        self.task = task
    }
}

/// What "today" is for the views. Due dates, `done:` dates and times are wall-clock values without a time zone
/// (docs/07), so the time zone matters in exactly one place: which calendar day an instant falls on.
public struct TaskViewContext: Sendable, Hashable {
    public let today: TaskDate
    /// The wall-clock time of now (minutes). A task due today at this time or earlier is overdue; nil (a context
    /// that only knows the day) leaves every task of today as due today, whatever its time.
    public let time: TaskTime?

    public init(today: TaskDate, time: TaskTime? = nil) {
        self.today = today
        self.time = time
    }

    /// The calendar day of `now` in `timeZone` (Gregorian calendar). Nil only for an instant outside the years
    /// 1...9999. If the user travels, the day changes and the due dates stay as written: a task due
    /// `2026-12-11` is overdue when it is 12 December in the current time zone.
    public init?(now: Date, timeZone: TimeZone) {
        guard let today = TaskDate(now, in: timeZone) else { return nil }
        self.today = today
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        time = TaskTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }

    /// A task is overdue when its due date is before today, or when it is today and has a time that has come
    /// (docs/07). A date without a time stays "today" for the whole day.
    public func isOverdue(_ due: TaskDue) -> Bool {
        if due.date != today { return due.date < today }
        guard let dueTime = due.time, let time else { return false }
        return dueTime <= time
    }

    /// The next moment after `now` at which `isOverdue` changes for a task with a due time: the next minute at which
    /// a due time of today is reached, or midnight. Nil when the context has no time.
    public func nextBoundary(after now: Date, timeZone: TimeZone, dueTimes: some Sequence<TaskTime>) -> Date? {
        guard let time else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // `nextDate` looks for the instant after `now`, so a time in the hour that the clocks repeat is taken in the
        // occurrence that is still ahead, never in the one that is already past.
        let wanted = dueTimes.filter { $0 > time }.min().map { DateComponents(hour: $0.hour, minute: $0.minute) }
        return calendar.nextDate(
            after: now, matching: wanted ?? DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
    }
}

/// The fixed views (docs/07, "Pohledy"); the raw value is the `view:` key of a `tasks` block.
public enum TaskView: String, Sendable, Hashable, CaseIterable {
    /// Open and in-progress tasks due today or earlier, grouped into overdue and today.
    case today
    /// Overdue: due before today, or today at a time that has come (`TaskViewContext.isOverdue`).
    case overdue
    /// Due after today and up to `TaskQuery.upcomingDays` days ahead, grouped by day.
    case upcoming
    /// State `[@]`.
    case inProgress = "in-progress"
    /// Open tasks without a due date.
    case noDate = "no-date"
    /// Open and in-progress tasks with the tag of `TaskQuery.tag`.
    case tag
    /// State `[~]`: not done, not cancelled, just not worked on now (docs/07).
    case postponed
    /// Done within the last `TaskQuery.doneDays` days according to `done:`.
    case done

    var baseStates: Set<TaskState> {
        switch self {
        case .today, .overdue, .upcoming, .tag: [.open, .inProgress]
        case .inProgress: [.inProgress]
        case .noDate: [.open]
        case .postponed: [.postponed]
        case .done: [.done]
        }
    }
}

public enum TaskGroupKind: Sendable, Hashable {
    case overdue
    case today
    /// The `upcoming` view: one group per day.
    case day(TaskDate)
    /// A view without grouping.
    case all
    /// The view by priority: one group per priority (high first).
    case priority(TaskPriority)
}

public struct TaskGroup: Sendable, Hashable {
    public let kind: TaskGroupKind
    public let entries: [TaskEntry]
}

/// A view with filters; also what a `tasks` block in a note describes (`TaskQuery.parse(block:)`).
public struct TaskQuery: Sendable, Hashable {
    public var view: TaskView
    /// Only notes in this folder (vault-relative path, also subfolders). Compared case-sensitively and in NFC.
    public var folder: String?
    /// Only tasks with this tag (without `#`). Required by `TaskView.tag`. Compared by ``TagKey`` (in NFC, without regard to case).
    public var tag: String?
    /// Only tasks with exactly this priority.
    public var priority: TaskPriority?
    /// Extra states to show (`include:` in a block); only `.done` and `.cancelled` make sense. They widen the
    /// states of the view, its other conditions (dates, tag, ...) still apply.
    public var include: Set<TaskState>
    /// At most this many tasks, taken from the sorted list; nil means no limit.
    public var limit: Int?
    /// How many days ahead `upcoming` looks (docs/07: 14).
    public var upcomingDays = 14
    /// How many days `done` looks back, today included (docs/07: 7 or 30): `done:` from `today - (n - 1)` on.
    public var doneDays = 7

    public init(
        view: TaskView, folder: String? = nil, tag: String? = nil, priority: TaskPriority? = nil,
        include: Set<TaskState> = [], limit: Int? = nil
    ) {
        self.view = view
        self.folder = folder
        self.tag = tag
        self.priority = priority
        self.include = include
        self.limit = limit
    }

    /// Evaluates the view over `entries`. A pure function: nothing but the arguments is read.
    ///
    /// Order: due date (no due date last; without a time before with a time), then priority (`!!!` first, none
    /// last), then note path, then line. The `done` view goes by `done:` descending first. Empty groups are
    /// left out. A `limit` below 1 gives an empty result.
    public func evaluate(_ entries: [TaskEntry], context: TaskViewContext) -> [TaskGroup] {
        if let limit, limit < 1 { return [] }
        let today = context.today
        let states = view.baseStates.union(include.intersection([.done, .cancelled]))
        let folderPrefix = normalizedFolder.map { $0 + "/" }
        let wantedTag = tag.flatMap { normalizedTag($0) }.map(TagKey.of)
        if view == .tag, wantedTag == nil { return [] }
        if view == .upcoming, upcomingDays < 1 { return [] }
        if view == .done, doneDays < 1 { return [] }
        // A window that reaches past year 1 or 9999 is cut at the edge of the calendar.
        let upcomingEnd = today.adding(days: max(upcomingDays, 0)) ?? TaskDate.latest
        let doneStart = today.adding(days: 1 - max(doneDays, 1)) ?? TaskDate.earliest

        var matched = entries.filter { entry in
            let task = entry.task
            guard states.contains(task.state) else { return false }
            if let folderPrefix, !entry.notePath.precomposedStringWithCanonicalMapping.hasPrefix(folderPrefix) {
                return false
            }
            if let wantedTag, !task.tags.contains(where: { TagKey.of($0) == wantedTag }) { return false }
            if let priority, task.priority != priority { return false }
            return matchesDates(task, context: context, upcomingEnd: upcomingEnd, doneStart: doneStart)
        }
        matched.sort(by: view == .done ? Self.doneOrder : Self.defaultOrder)
        if let limit { matched = Array(matched.prefix(limit)) }
        return group(matched, context: context)
    }

    private func matchesDates(
        _ task: TaskItem, context: TaskViewContext, upcomingEnd: TaskDate, doneStart: TaskDate
    ) -> Bool {
        let today = context.today
        return switch view {
        case .today: task.due.map { $0.date <= today } ?? false
        case .overdue: task.due.map { context.isOverdue($0) } ?? false
        case .upcoming: task.due.map { $0.date > today && $0.date <= upcomingEnd } ?? false
        case .noDate: task.due == nil
        case .done: task.completedOn.map { $0 >= doneStart } ?? false
        case .inProgress, .postponed, .tag: true
        }
    }

    private func group(_ entries: [TaskEntry], context: TaskViewContext) -> [TaskGroup] {
        guard !entries.isEmpty else { return [] }
        switch view {
        case .today:
            let overdue = entries.filter { $0.task.due.map { context.isOverdue($0) } ?? false }
            let current = entries.filter {
                $0.task.due.map { $0.date == context.today && !context.isOverdue($0) } ?? false
            }
            return [
                overdue.isEmpty ? nil : TaskGroup(kind: .overdue, entries: overdue),
                current.isEmpty ? nil : TaskGroup(kind: .today, entries: current),
            ].compactMap { $0 }
        case .upcoming:
            // Entries are sorted by due date, so a day is a run; each run is built once (linear time).
            var groups: [TaskGroup] = []
            var day: TaskDate?
            var run: [TaskEntry] = []
            for entry in entries {
                guard let entryDay = entry.task.due?.date else { continue }
                if entryDay != day {
                    if let day { groups.append(TaskGroup(kind: .day(day), entries: run)) }
                    day = entryDay
                    run = []
                }
                run.append(entry)
            }
            if let day { groups.append(TaskGroup(kind: .day(day), entries: run)) }
            return groups
        default:
            return [TaskGroup(kind: .all, entries: entries)]
        }
    }

    private var normalizedFolder: String? {
        guard let folder else { return nil }
        let trimmed = folder.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        return trimmed.isEmpty ? nil : trimmed.precomposedStringWithCanonicalMapping
    }

    private func normalizedTag(_ raw: String) -> String? {
        let name = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        return name.isEmpty ? nil : name.precomposedStringWithCanonicalMapping
    }

    private static func defaultOrder(_ lhs: TaskEntry, _ rhs: TaskEntry) -> Bool {
        let (a, b) = (lhs.task, rhs.task)
        if a.due != b.due {
            switch (a.due, b.due) {
            case (nil, _): return false
            case (_, nil): return true
            case (let left?, let right?): return left < right
            }
        }
        if a.priority != b.priority {
            switch (a.priority, b.priority) {
            case (nil, _): return false
            case (_, nil): return true
            case (let left?, let right?): return left > right
            }
        }
        if lhs.notePath != rhs.notePath { return lhs.notePath < rhs.notePath }
        return a.lineNumber < b.lineNumber
    }

    private static func doneOrder(_ lhs: TaskEntry, _ rhs: TaskEntry) -> Bool {
        if lhs.task.completedOn != rhs.task.completedOn {
            switch (lhs.task.completedOn, rhs.task.completedOn) {
            case (nil, _): return false
            case (_, nil): return true
            case (let left?, let right?): return left > right
            }
        }
        return defaultOrder(lhs, rhs)
    }
}
