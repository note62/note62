import SharedUI
import SwiftUI
import TasksKit
import UIKit
import UserNotifications

/// The badge of the app icon (docs/07): one for all windows and the background. `AppIconBadge` decides, this file
/// only talks to the system.
@MainActor
enum AppIconBadges {
    static let shared: AppIconBadge = {
        let badge = AppIconBadge(center: SystemBadgeCenter())
        // The dialog of the permission can only be shown to an app in front.
        badge.mayAskPermission = { UIApplication.shared.applicationState != .background }
        return badge
    }()
}

/// `UNUserNotificationCenter` behind `AppBadgeCenter`. The coming days are local notifications without a title, a
/// text or a sound: the system sets the badge at midnight and shows nothing.
@MainActor
private final class SystemBadgeCenter: AppBadgeCenter {
    private var center: UNUserNotificationCenter { .current() }
    private static let prefix = UserNotificationsCenter.badgeIdentifierPrefix

    func authorization() async -> BadgeAuthorization {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .denied || settings.badgeSetting == .disabled { return .denied }
        return settings.badgeSetting == .enabled ? .allowed : .notRequested
    }

    func requestAuthorization() async {
        _ = try? await center.requestAuthorization(options: [.badge])
    }

    func setBadge(_ count: Int) async {
        try? await center.setBadgeCount(count)
    }

    func otherPendingCount() async -> Int {
        await center.pendingNotificationRequests().filter { !$0.identifier.hasPrefix(Self.prefix) }.count
    }

    func replaceScheduled(_ days: [TaskBadgeDay]) async {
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

/// Keeps the badge in step with the vault of the window on the screen. A window that is only coming to the front or
/// still opening its vault leaves the badge as it is.
private struct SceneAppIconBadge: ViewModifier {
    let model: AppModel
    /// The window has tried to open its vault: before that the welcome screen does not mean there is none.
    let hasStarted: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(TaskNotificationService.self) private var notifications
    @AppStorage(TaskBadgeSettings.appIconKey) private var enabled = TaskBadgeSettings.appIconByDefault

    /// Everything after which the number or the plan may be another.
    private struct Key: Equatable {
        var isActive: Bool
        var hasStarted: Bool
        var isWelcome: Bool
        var session: ObjectIdentifier?
        var isReady: Bool
        var indexRevision: Int?
        var dayRevision: Int?
        var counts: TaskViewCounts?
        /// The reminders take room among the pending notifications of the app.
        var reminders: Int
        var enabled: Bool
    }

    private var key: Key {
        var isWelcome = false
        if case .welcome = model.phase { isWelcome = true }
        let session = model.session
        return Key(
            isActive: scenePhase == .active, hasStarted: hasStarted, isWelcome: isWelcome,
            session: session.map(ObjectIdentifier.init),
            isReady: session.map { !$0.isLoading && $0.indexState == .ready } ?? false,
            indexRevision: session?.indexRevision, dayRevision: session?.dayRevision, counts: session?.taskCounts,
            reminders: notifications.scheduled.count, enabled: enabled)
    }

    func body(content: Content) -> some View {
        content.task(id: key) {
            let key = key
            guard key.isActive, key.hasStarted else { return }
            if let session = model.session {
                await AppIconBadges.shared.update(session: session)
            } else if key.isWelcome {
                await AppIconBadges.shared.update(session: nil)
            }
        }
    }
}

extension View {
    /// The app icon shows the number of unfinished tasks of the vault in this window.
    func appIconBadge(for model: AppModel, hasStarted: Bool) -> some View {
        modifier(SceneAppIconBadge(model: model, hasStarted: hasStarted))
    }
}
