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

    /// The count and the next task at `now`; nil when the snapshot does not reach this day. The next task goes by
    /// time among those not in `checked` (the tasks ``waiting(_:)``): the first task of today whose time is still
    /// ahead, else a task of today without a time, else one of an earlier day. A task of today whose time has passed
    /// comes only when nothing else is left.
    public func lockScreen(at now: Date, calendar: Calendar, checked: Set<String>) -> WidgetLockScreen? {
        let today = today(at: now, calendar: calendar)
        guard !today.isOutdated else { return nil }
        let day = Self.day(now, calendar: calendar)
        let open = today.rows.filter { !checked.contains($0.id) }
        let ofToday = open.filter { $0.item.day == day }
        // `HH:mm`, so the earliest is the smallest; `min` keeps the listed order of equal times.
        let ahead = ofToday.filter { $0.item.time != nil && !$0.isOverdue }
            .min { ($0.item.time ?? "") < ($1.item.time ?? "") }
        let next =
            ahead ?? ofToday.first { $0.item.time == nil } ?? open.first { $0.item.day < day } ?? open.first
        return WidgetLockScreen(total: today.count(without: checked), next: next)
    }
}
