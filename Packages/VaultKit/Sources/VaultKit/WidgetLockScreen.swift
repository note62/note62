import Foundation

/// What the widgets of the lock screen show (docs/10).
public struct WidgetLockScreen: Equatable, Sendable {
    /// The tasks due by now that are not checked, as the widget Today counts them.
    public var total: Int
    /// The next task to do, nil when there is none or none of the listed ones.
    public var next: WidgetToday.Row?
}

extension WidgetToday {
    /// The number of tasks without those checked in a widget, which the app has not written yet.
    public func count(without checked: Set<String>) -> Int {
        total - rows.filter { checked.contains($0.id) }.count
    }
}

extension WidgetSnapshot {
    public static let lockScreenKind = "lockScreen"

    /// The count and the next task at `now`; nil when the snapshot does not reach this day. The next task is the
    /// first one the widget Today lists (overdue first) that is not in `checked`, the tasks ``waiting(_:)``.
    public func lockScreen(at now: Date, calendar: Calendar, checked: Set<String>) -> WidgetLockScreen? {
        let today = today(at: now, calendar: calendar)
        guard !today.isOutdated else { return nil }
        return WidgetLockScreen(
            total: today.count(without: checked), next: today.rows.first { !checked.contains($0.id) })
    }
}
