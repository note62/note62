import Foundation

/// The number on the Dock icon (docs/07): tasks that are neither done nor cancelled and are due today or earlier.
/// Postponed tasks (`[~]`) are not counted. A pure function over the tasks and the day, like the views.
public enum TaskDockBadge {
    /// The tasks of the view Today: open and in-progress, due today (any time) or before today.
    public static func count(of entries: [TaskEntry], context: TaskViewContext) -> Int {
        TaskQuery(view: .today).evaluate(entries, context: context).reduce(0) { $0 + $1.entries.count }
    }

    /// The text of the badge for a count; `nil` (no badge) for zero or less.
    public static func label(forCount count: Int) -> String? {
        count > 0 ? String(count) : nil
    }
}
