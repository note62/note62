import Foundation
import IconKit
import SwiftUI
import TasksKit

/// The names of groups of tasks by their state: a lane of a board, a view of tasks. "Open" and "Done" are buttons as
/// well, and other languages need another word there, so these have keys of their own. The state of one task is
/// `task.state.open` and `task.state.done`.
public enum TaskGroupText {
    public static var open: String { String(localized: "task.group.open", defaultValue: "Open") }
    public static var done: String { String(localized: "task.group.done", defaultValue: "Done") }
}

/// The names of the views of tasks (the sidebar and tabs of the Mac, the segments of the phone).
public enum TaskViewTitle {
    public static func text(_ kind: TaskViewKind) -> Text {
        switch kind {
        case .today: Text("Today")
        case .overdue: Text("Overdue")
        case .upcoming: Text("Upcoming")
        case .inProgress: Text("In Progress")
        case .postponed: Text("Postponed")
        case .noDate: Text("No Date")
        case .done: Text(verbatim: TaskGroupText.done)
        case .byArea: Text("By Area")
        case .byPriority: Text("By Priority")
        case .tag(let name): Text(verbatim: "#\(name)")
        }
    }

    /// The title of a tab that shows the view.
    public static func string(_ kind: TaskViewKind) -> String {
        switch kind {
        case .today: String(localized: "Today")
        case .overdue: String(localized: "Overdue")
        case .upcoming: String(localized: "Upcoming")
        case .inProgress: String(localized: "In Progress")
        case .postponed: String(localized: "Postponed")
        case .noDate: String(localized: "No Date")
        case .done: TaskGroupText.done
        case .byArea: String(localized: "By Area")
        case .byPriority: String(localized: "By Priority")
        case .tag(let name): "#\(name)"
        }
    }

    /// The small icon of the tab of a view.
    public static func symbol(_ kind: TaskViewKind) -> AppIcon {
        switch kind {
        case .today: .sunrise
        case .overdue: .errorCircle
        case .upcoming: .calendarClock
        case .inProgress: .inProgress
        case .postponed: .history
        case .noDate: .inbox
        case .done: .checkCircle
        case .byArea: .area
        case .byPriority: .priority
        case .tag: .number
        }
    }
}

/// Dates of tasks as `Date` and back (the calendar of the person, the day written in the note).
public enum TaskDates {
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// Noon of the day, so that a day more or less is never in doubt.
    public static func date(_ day: TaskDate) -> Date? {
        calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
    }

    public static func day(_ date: Date) -> TaskDate? { TaskDate(date, in: .current) }
}

/// The due date as a short text: "Today", "Tomorrow", else the day and month, with the time when there is one. The
/// day and the time are written the way `locale` does (the month, the 12 or 24 hours); the file keeps `HH:MM`.
public enum TaskDueText {
    public static func text(_ due: TaskDue, now: Date = Date(), locale: Locale = .current) -> String {
        var parts: [String] = []
        if let today = TaskDates.day(now) {
            if due.date == today {
                parts.append(String(localized: "Today"))
            } else if due.date == today.adding(days: 1) {
                parts.append(String(localized: "Tomorrow"))
            } else if let date = TaskDates.date(due.date) {
                let sameYear = due.date.year == today.year
                parts.append(
                    sameYear
                        ? date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
                        : date.formatted(.dateTime.day().month(.abbreviated).year().locale(locale)))
            }
        }
        if parts.isEmpty { parts.append("\(due.date)") }
        if let time = due.time { parts.append(time.formatted(locale: locale)) }
        return parts.joined(separator: " ")
    }
}

/// The explanation of a change of a task that was not written.
public enum TaskEditFailureText {
    public static func message(_ failure: TaskEditFailure) -> String {
        switch failure {
        case .stale:
            String(localized: "The note changed in the meantime. The view was read again, try the change once more.")
        case .refused:
            String(
                localized:
                    "This change is not possible. A text cannot hold a date, priority or repeat; change them in their own fields."
            )
        case .locking: String(localized: "The note is being locked, so nothing was written.")
        case .unavailable: String(localized: "The note cannot be written.")
        }
    }
}

extension TaskViewSection {
    /// The heading of the group: Overdue, Today, a day, or the folder, area or project of a grouped view (empty
    /// for the one group of a view that is not grouped). `dayText` writes the heading of a day.
    public func title(grouping: TaskGrouping?, dayText: (Date) -> String) -> String {
        if let bucket { return Self.bucketTitle(bucket, grouping: grouping) }
        return switch kind {
        case .overdue: String(localized: "Overdue")
        case .today: String(localized: "Today")
        case .day(let date): TaskDates.date(date).map(dayText) ?? "\(date)"
        case .all: ""
        case .priority(.high): String(localized: "High Priority")
        case .priority(.medium): String(localized: "Medium Priority")
        case .priority(.low): String(localized: "Low Priority")
        }
    }

    private static func bucketTitle(_ bucket: TaskViewBucket, grouping: TaskGrouping?) -> String {
        switch bucket.key {
        case .folder(let name), .project(let name): return name
        case .area(let name):
            return bucket.hasFolder ? name : String(localized: "\(name) (no folder)")
        case .unassigned:
            switch grouping {
            case .area: return String(localized: "No Area")
            case .project: return String(localized: "No Project")
            default: return String(localized: "Outside Folders")
            }
        }
    }
}
