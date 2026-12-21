import Foundation

/// A task as the planner of reminders sees it: what the index knows, nothing more.
public struct ReminderCandidate: Sendable, Hashable {
    /// The stable identity of the task (docs/07).
    public var id: String
    public var notePath: String
    /// 0-based line of the task in the note.
    public var line: Int
    /// The line of the task as the index holds it (used to find the task again before an action changes it).
    public var source: String
    public var text: String
    public var state: TaskState
    public var due: TaskDue?
    public var recurrence: TaskRecurrence?
    public var priority: TaskPriority?
    /// The task comes from a locked note: it never produces a reminder (docs/16).
    public var isLocked: Bool

    public init(
        id: String, notePath: String, line: Int, source: String, text: String, state: TaskState, due: TaskDue?,
        recurrence: TaskRecurrence? = nil, priority: TaskPriority? = nil, isLocked: Bool = false
    ) {
        self.id = id
        self.notePath = notePath
        self.line = line
        self.source = source
        self.text = text
        self.state = state
        self.due = due
        self.recurrence = recurrence
        self.priority = priority
        self.isLocked = isLocked
    }
}

/// What the planner may remind of (docs/07, "Termín a notifikace").
public struct ReminderSettings: Sendable, Hashable {
    public static let defaultTime = TaskTime(hour: 8, minute: 0) ?? TaskTime(hour: 0, minute: 0)!
    /// The system keeps 64 pending notifications per app; the planner leaves some room (docs/07).
    public static let defaultLimit = 60

    /// The time of a reminder of a task whose due date has no time. `nil`: such tasks give no reminder.
    public var defaultTime: TaskTime?
    /// At most this many reminders are planned (the nearest ones).
    public var limit: Int

    public init(defaultTime: TaskTime? = ReminderSettings.defaultTime, limit: Int = ReminderSettings.defaultLimit) {
        self.defaultTime = defaultTime
        self.limit = limit
    }
}

/// One reminder to schedule.
public struct PlannedReminder: Sendable, Hashable, Identifiable {
    /// The identity of the task; one task has at most one reminder (its nearest occurrence).
    public var id: String
    public var notePath: String
    public var line: Int
    public var source: String
    public var text: String
    public var priority: TaskPriority?
    /// The wall-clock date and time of the reminder (no time zone, like the due date in the note).
    public var date: TaskDate
    public var time: TaskTime
    /// The instant of the reminder in the time zone the plan was made for.
    public var fireDate: Date
    /// The reminder is for an occurrence after the one written in the note (a recurring task that is behind).
    public var isLaterOccurrence: Bool
}

/// Works out which reminders to schedule. A pure function: nothing but the arguments is read.
public enum TaskReminderPlanner {
    /// The nearest `settings.limit` reminders after `now`, in time order.
    ///
    /// - Only open and in-progress tasks with a due date count. A due date with a time reminds at that time, one
    ///   without a time at `settings.defaultTime` (none: no reminder). The date and time are wall-clock values, so
    ///   the instant is worked out in `timeZone`; planning again in another time zone moves the instants, not
    ///   the wall-clock times.
    /// - A task that repeats has one reminder, for its nearest occurrence: the due date in the note when it is
    ///   still ahead, otherwise the first occurrence that is not before today, the one that completing the task
    ///   would give (`TaskRecurrence.nextOccurrence`). A task that does not repeat and is late gives nothing.
    /// - Tasks of locked notes give nothing. Candidates with the same identity give one reminder.
    public static func plan(
        _ candidates: [ReminderCandidate], now: Date, timeZone: TimeZone, settings: ReminderSettings = .init()
    ) -> [PlannedReminder] {
        guard settings.limit > 0, let today = TaskDate(now, in: timeZone) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var seen = Set<String>()
        var planned: [PlannedReminder] = []
        for candidate in candidates {
            guard !candidate.isLocked, candidate.state == .open || candidate.state == .inProgress,
                let due = candidate.due, let time = due.time ?? settings.defaultTime,
                seen.insert(candidate.id).inserted
            else { continue }
            var date = due.date
            var later = false
            var fire = instant(date, time, calendar)
            if let recurrence = candidate.recurrence {
                // The occurrence in the note is over: the nearest one is what completing the task would give.
                // When even that one is over (today, earlier than now), the one after it is.
                // The original due date stays the base, so a clamped day (31 January -> 28 February) is not lost.
                // With `after done` it is counted from today, the day a completion now would be on. The end of the
                // series (`until`, `<N>x`) counts: an occurrence it does not allow gives no reminder.
                let base = recurrence.afterDone ? today : due.date
                var floor = today
                var index = 0
                for _ in 0..<2 where fire.map({ $0 <= now }) ?? true {
                    index += 1
                    guard let next = recurrence.nextOccurrence(after: base, notBefore: floor),
                        recurrence.allows(index, at: next)
                    else {
                        fire = nil
                        break
                    }
                    date = next
                    later = true
                    fire = instant(next, time, calendar)
                    guard let after = next.adding(days: 1) else { break }
                    floor = after
                }
            }
            guard let fire, fire > now else { continue }
            planned.append(
                PlannedReminder(
                    id: candidate.id, notePath: candidate.notePath, line: candidate.line, source: candidate.source,
                    text: candidate.text, priority: candidate.priority, date: date, time: time, fireDate: fire,
                    isLaterOccurrence: later))
        }
        planned.sort { ($0.fireDate, $0.notePath, $0.line, $0.id) < ($1.fireDate, $1.notePath, $1.line, $1.id) }
        return Array(planned.prefix(settings.limit))
    }

    /// The instant of a wall-clock time in the calendar's time zone. A time that does not exist (the hour skipped
    /// when the clocks go forward) is moved past the gap by the calendar.
    static func instant(_ date: TaskDate, _ time: TaskTime, _ calendar: Calendar) -> Date? {
        calendar.date(
            from: DateComponents(
                year: date.year, month: date.month, day: date.day, hour: time.hour, minute: time.minute))
    }
}
