import Foundation
import TasksKit
import UserNotifications

/// `UNUserNotificationCenter` behind `TaskNotificationCenter`. Create it once, at launch (it becomes the delegate
/// of the system center, so a button that launches the app is delivered to it). It needs an app bundle, so no test
/// makes one.
@MainActor
public final class UserNotificationsCenter: NSObject, TaskNotificationCenter {
    static let categoryIdentifier = "note62.task"
    static let identifierPrefix = "note62.task."
    /// The start of the identifiers of the scheduled badges of the app icon (iOS).
    public nonisolated static let badgeIdentifierPrefix = "note62.badge."

    public var onResponse: (@MainActor (TaskNotificationResponse) async -> Void)?
    private let center: UNUserNotificationCenter

    public override init() {
        center = UNUserNotificationCenter.current()
        super.init()
        center.delegate = self
    }

    public func authorization() async -> NotificationAuthorization {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        // The Dock badge may have asked for the badge only (docs/07): the alerts were never asked for.
        default: return settings.alertSetting == .notSupported ? .notDetermined : .authorized
        }
    }

    public func requestAuthorization() async -> Bool {
        #if os(iOS)
        // The badge comes with them, so the badge of the app icon does not have to ask again (docs/07).
        let options: UNAuthorizationOptions = [.alert, .sound, .badge]
        #else
        let options: UNAuthorizationOptions = [.alert, .sound]
        #endif
        return (try? await center.requestAuthorization(options: options)) ?? false
    }

    public func configureActions(_ strings: TaskNotificationStrings) {
        let actions = [
            UNNotificationAction(identifier: TaskReminderAction.done.rawValue, title: strings.done, options: []),
            UNNotificationAction(identifier: TaskReminderAction.snooze.rawValue, title: strings.snooze, options: []),
            UNNotificationAction(
                identifier: TaskReminderAction.tomorrow.rawValue, title: strings.tomorrow, options: []),
        ]
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier, actions: actions, intentIdentifiers: [], options: [])
        center.setNotificationCategories([category])
    }

    public func replacePending(with reminders: [ScheduledReminder], ofVaults vaults: Set<UUID>?) async {
        let wanted = Dictionary(
            reminders.map { (Self.identifierPrefix + $0.reminder.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pending = await center.pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
            .map { request in
                PendingNotification(
                    identifier: request.identifier,
                    vaultID: Self.reminder(in: request.content.userInfo)?.vaultID,
                    fireDate: (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
                )
            }
        let change = PendingReplacement(
            pending: pending, wanted: wanted.mapValues(\.reminder.fireDate), vaults: vaults,
            limit: ReminderSettings.defaultLimit)
        if !change.remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: change.remove) }
        for (identifier, scheduled) in wanted where change.add.contains(identifier) {
            // Adding a request with an identifier that exists replaces it.
            try? await center.add(
                UNNotificationRequest(identifier: identifier, content: content(scheduled), trigger: trigger(scheduled)))
        }
    }

    public func deliveredReminders() async -> [DeliveredReminder] {
        await center.deliveredNotifications().compactMap { Self.reminder(in: $0.request.content.userInfo) }
    }

    public func removeDelivered(_ reminders: [DeliveredReminder]) async {
        let identifiers = reminders.map { Self.identifierPrefix + $0.taskID }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    // MARK: Content

    /// The title is the task, the subtitle the note. A task of a locked note is never planned, so no text of a locked
    /// note gets here.
    private func content(_ scheduled: ScheduledReminder) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = scheduled.reminder.text
        content.subtitle = scheduled.noteName
        content.sound = .default
        content.categoryIdentifier = Self.categoryIdentifier
        content.userInfo = [
            "vault": scheduled.vaultID.uuidString, "task": scheduled.reminder.id,
            "path": scheduled.reminder.notePath, "line": scheduled.reminder.line,
            "source": scheduled.reminder.source, "date": scheduled.reminder.date.description,
        ]
        return content
    }

    /// Fires at the instant the planner worked out. The components carry the time zone, so the notification is
    /// not moved when the zone changes; the plan is made again then.
    private func trigger(_ scheduled: ScheduledReminder) -> UNNotificationTrigger {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        var components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: scheduled.reminder.fireDate)
        components.timeZone = calendar.timeZone
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    nonisolated private static func reminder(in info: [AnyHashable: Any]) -> DeliveredReminder? {
        guard let vault = (info["vault"] as? String).flatMap(UUID.init(uuidString:)), let task = info["task"] as? String
        else { return nil }
        return DeliveredReminder(vaultID: vault, taskID: task)
    }

    nonisolated static func response(in info: [AnyHashable: Any], action: String) -> TaskNotificationResponse? {
        guard let delivered = reminder(in: info), let path = info["path"] as? String, let line = info["line"] as? Int,
            let source = info["source"] as? String
        else { return nil }
        let kind: TaskNotificationResponse.Kind
        if let chosen = TaskReminderAction(rawValue: action) {
            kind = .action(chosen)
        } else if action == UNNotificationDefaultActionIdentifier {
            kind = .open
        } else {
            return nil
        }
        return TaskNotificationResponse(
            kind: kind, vaultID: delivered.vaultID, taskID: delivered.taskID, notePath: path, line: line,
            source: source, occurrence: (info["date"] as? String).flatMap(TaskDate.init))
    }
}

extension UserNotificationsCenter: UNUserNotificationCenterDelegate {
    /// A notification is shown also while the app is in front.
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // A scheduled number of the app icon (iOS) has nothing to show.
        let isBadge = notification.request.identifier.hasPrefix(Self.badgeIdentifierPrefix)
        completionHandler(isBadge ? [.badge] : [.banner, .list, .sound])
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let parsed = Self.response(
            in: response.notification.request.content.userInfo, action: response.actionIdentifier)
        nonisolated(unsafe) let finish = completionHandler
        Task { @MainActor in
            if let parsed { await self.onResponse?(parsed) }
            finish()
        }
    }
}
