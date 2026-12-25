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
    /// The date the reminder was about; `nil` when the notification does not say (an older version delivered it).
    public var occurrence: TaskDate?

    public init(
        now: Date, timeZone: TimeZone = .current, snooze: TimeInterval = 3600, occurrence: TaskDate? = nil
    ) {
        self.now = now
        self.timeZone = timeZone
        self.snooze = snooze
        self.occurrence = occurrence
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
            // A series that goes on gets its next occurrence; the last one (`until`, `1x`) is completed plainly.
            let reminded = context.occurrence
            if target.next(completedOn: today, reminded: reminded) != nil {
                return TaskItem.completeRecurring(
                    in: text, line: target.lineNumber, today: today, reminded: reminded)?.text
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
        var later = context.now.addingTimeInterval(context.snooze)
        // The hour that the clocks repeat (autumn) is there twice, and a wall-clock time cannot say which one: it
        // reads as the first, which may be before `now`, and the reminder would never come. Then the due time
        // goes past the repeated hour (one hour later in real time than asked, but not lost).
        let unit: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        let read = calendar.date(from: calendar.dateComponents(unit, from: later))
        if let read, read.addingTimeInterval(60) <= later {
            later = later.addingTimeInterval(later.timeIntervalSince(read))
        }
        let parts = calendar.dateComponents(unit, from: later)
        guard let year = parts.year, let month = parts.month, let day = parts.day, let hour = parts.hour,
            let minute = parts.minute, let date = TaskDate(year: year, month: month, day: day),
            let time = TaskTime(hour: hour, minute: minute)
        else { return nil }
        return TaskDue(date: date, time: time)
    }
}
