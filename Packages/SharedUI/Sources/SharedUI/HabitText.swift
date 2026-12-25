import EditorKit
import Foundation
import TasksKit

/// The mark in the check box of a habit: every state has one, not only a color (#1052).
public enum HabitMark: Sendable, Hashable {
    /// Green, a check mark.
    case done
    /// A green outline, a check mark.
    case doneToday
    /// No color, no mark.
    case open
    /// Yellow, `!`.
    case urgent
    /// Red, `×`.
    case missed

    public init(_ status: HabitStatus) {
        self =
            switch status.state {
            case .done: .done
            case .doneToday: .doneToday
            case .open: .open
            case .urgent: .urgent
            case .missed: .missed
            // The record still says whether the day is checked.
            case .unreadableGoal: status.isCheckedToday ? .doneToday : .open
            }
    }
}

/// The texts of a habit in the list and in Today.
public enum HabitText {
    /// What stands behind the name in the list: "1 of 3", "today", "done today".
    public static func progress(_ habit: Habit) -> String {
        if case .unreadable = habit.goal { return String(localized: "Goal can’t be read") }
        switch habit.goal {
        case .daily, .weekdays:
            if habit.status.isCheckedToday { return String(localized: "done today") }
            return habit.status.isPlannedToday ? String(localized: "today") : ""
        case .perWeek, .perMonth, .unreadable:
            guard let progress = habit.status.progress else { return "" }
            return String(localized: "\(progress.done) of \(progress.target)")
        }
    }

    public static func goal(_ goal: HabitGoal) -> String {
        switch goal {
        case .daily: String(localized: "every day")
        case .weekdays(let days): days.map { RecurrenceLabel.weekdayName($0) }.joined(separator: ", ")
        case .perWeek(1): String(localized: "every week")
        case .perWeek(let times): String(localized: "\(times)× a week")
        case .perMonth(let times): String(localized: "\(times)× a month")
        case .unreadable: String(localized: "Goal can’t be read")
        }
    }

    /// What stands behind the name in Today: the goal, and how far it is where the period is more than the day.
    public static func todayDetail(_ habit: Habit) -> String {
        switch habit.goal {
        case .daily, .weekdays, .unreadable: goal(habit.goal)
        case .perWeek, .perMonth: "\(goal(habit.goal)), \(progress(habit))"
        }
    }

    /// The mark in words, for VoiceOver and the help tag.
    public static func state(_ mark: HabitMark) -> String {
        switch mark {
        case .done: String(localized: "Goal met")
        case .doneToday: String(localized: "Done today, goal not met yet")
        case .open: String(localized: "Still time")
        case .urgent: String(localized: "Today cannot be skipped")
        case .missed: String(localized: "Cannot be met this time")
        }
    }

    public static func failure(_ failure: TaskEditFailure) -> String {
        switch failure {
        case .refused: String(localized: "The day could not be saved.")
        case .stale, .locking, .unavailable: TaskEditFailureText.message(failure)
        }
    }
}
