import Foundation
import TasksKit
import UserNotifications

/// `UNUserNotificationCenter` behind `AppBadgeCenter`. The coming days are local notifications without a title, a
/// text or a sound: the system sets the badge at midnight and shows nothing. It needs an app bundle, so no test makes
/// one.
@MainActor
public final class SystemBadgeCenter: AppBadgeCenter {
    private var center: UNUserNotificationCenter { .current() }
    private static let prefix = UserNotificationsCenter.badgeIdentifierPrefix

    public init() {}

    public func authorization() async -> BadgeAuthorization {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .denied || settings.badgeSetting == .disabled { return .denied }
        return settings.badgeSetting == .enabled ? .allowed : .notRequested
    }

    public func requestAuthorization() async {
        _ = try? await center.requestAuthorization(options: [.badge])
    }

    public func setBadge(_ count: Int) async {
        try? await center.setBadgeCount(count)
    }

    public func otherPendingCount() async -> Int {
        await center.pendingNotificationRequests().filter { !$0.identifier.hasPrefix(Self.prefix) }.count
    }

    public func replaceScheduled(_ days: [TaskBadgeDay]) async {
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        if !old.isEmpty { center.removePendingNotificationRequests(withIdentifiers: old) }
        for day in days {
            let content = UNMutableNotificationContent()
            content.badge = NSNumber(value: day.count)
            // Midnight of the wall clock: it stays midnight when the time zone changes.
            let midnight = DateComponents(
                year: day.date.year, month: day.date.month, day: day.date.day, hour: 0, minute: 0)
            let trigger = UNCalendarNotificationTrigger(dateMatching: midnight, repeats: false)
            try? await center.add(
                UNNotificationRequest(
                    identifier: Self.prefix + day.date.description, content: content, trigger: trigger))
        }
    }
}
