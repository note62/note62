import Foundation

/// What the buttons of a reminder do to the task line (docs/07, "Termín a notifikace").
public enum TaskReminderAction: String, Sendable, Hashable, CaseIterable {
    /// Marks the task done; a recurring task gets its next occurrence, like ⌘Enter in the editor.
    case done
    /// Moves the due time `ReminderActionContext.snooze` ahead of now (the date moves too after midnight).
    case snooze
    /// Moves the due date to tomorrow; the time stays.
    case tomorrow
}

/// When the action happens, and how long a snooze is.
public struct ReminderActionContext: Sendable {
    public var now: Date
    public var timeZone: TimeZone
    /// Snooze in seconds (docs/07: 1 h).
    public var snooze: TimeInterval

    public init(now: Date, timeZone: TimeZone = .current, snooze: TimeInterval = 3600) {
        self.now = now
        self.timeZone = timeZone
        self.snooze = snooze
    }
}

extension TaskReminderAction {
    /// Applies the action to the task on `line` of the note `text` and returns the whole new text, or nil when
    /// nothing can be changed: the line is not an open task (any more), its text is not `expectedSource`, or
    /// the action does not apply.
    ///
    /// `expectedSource` is the line as the reminder knew it. When the line moved (the note was edited since), the
    /// one open task with exactly that source is taken instead; a source that is missing or that is there more
    /// than once changes nothing, so a wrong task is never touched.
    public func apply(
        to text: String, line: Int, expectedSource: String, context: ReminderActionContext
    ) -> String? {
        let tasks = TaskItem.parseAll(in: text).filter { $0.state == .open || $0.state == .inProgress }
        let target: TaskItem
        if let here = tasks.first(where: { $0.lineNumber == line && $0.source == expectedSource }) {
            target = here
        } else {
            let same = tasks.filter { $0.source == expectedSource }
            guard same.count == 1, let only = same.first else { return nil }
            target = only
        }
        guard let today = TaskDate(context.now, in: context.timeZone) else { return nil }
        switch self {
        case .done:
            if target.recurrence != nil {
                return TaskItem.completeRecurring(in: text, line: target.lineNumber, today: today)?.text
            }
            return TaskItem.edit(in: text, line: target.lineNumber) { $0.setState(.done, completedOn: today) }
        case .snooze:
            guard let due = Self.snoozed(context) else { return nil }
            return TaskItem.edit(in: text, line: target.lineNumber) { $0.setDue(due) }
        case .tomorrow:
            guard let tomorrow = today.adding(days: 1) else { return nil }
            let time = target.due?.time
            return TaskItem.edit(in: text, line: target.lineNumber) { $0.setDue(TaskDue(date: tomorrow, time: time)) }
        }
    }

    /// `now` plus the snooze, as a wall-clock due date and time in the time zone of the context.
    private static func snoozed(_ context: ReminderActionContext) -> TaskDue? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = context.timeZone
        let later = context.now.addingTimeInterval(context.snooze)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: later)
        guard let year = parts.year, let month = parts.month, let day = parts.day, let hour = parts.hour,
            let minute = parts.minute, let date = TaskDate(year: year, month: month, day: day),
            let time = TaskTime(hour: hour, minute: minute)
        else { return nil }
        return TaskDue(date: date, time: time)
    }
}
