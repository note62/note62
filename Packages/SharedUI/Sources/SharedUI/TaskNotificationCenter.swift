import Foundation
import TasksKit

/// Whether the app may show notifications.
public enum NotificationAuthorization: Sendable, Equatable {
    case notDetermined
    case denied
    case authorized
}

/// A reminder of a task of one vault, as it goes to the system.
public struct ScheduledReminder: Sendable, Hashable {
    public var vaultID: UUID
    public var reminder: PlannedReminder
    /// The note of the task without the folder and the extension (the subtitle of the notification).
    public var noteName: String

    public init(vaultID: UUID, reminder: PlannedReminder, noteName: String) {
        self.vaultID = vaultID
        self.reminder = reminder
        self.noteName = noteName
    }
}

/// A notification that is in the notification center.
public struct DeliveredReminder: Sendable, Hashable {
    public var vaultID: UUID
    public var taskID: String

    public init(vaultID: UUID, taskID: String) {
        self.vaultID = vaultID
        self.taskID = taskID
    }
}

/// What the user did with a delivered notification.
public struct TaskNotificationResponse: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// A click on the notification: show the note at the task.
        case open
        /// One of the buttons.
        case action(TaskReminderAction)
    }

    public var kind: Kind
    public var vaultID: UUID
    public var taskID: String
    public var notePath: String
    public var line: Int
    /// The line of the task as it was when the notification was planned.
    public var source: String

    public init(kind: Kind, vaultID: UUID, taskID: String, notePath: String, line: Int, source: String) {
        self.kind = kind
        self.vaultID = vaultID
        self.taskID = taskID
        self.notePath = notePath
        self.line = line
        self.source = source
    }
}

/// The titles of the buttons of a notification (localized by the app).
public struct TaskNotificationStrings: Sendable {
    public var done: String
    public var snooze: String
    public var tomorrow: String

    public init(done: String, snooze: String, tomorrow: String) {
        self.done = done
        self.snooze = snooze
        self.tomorrow = tomorrow
    }
}

/// The system notification center as the app uses it. `UserNotificationsCenter` is the real one; the tests use a
/// fake, so no test needs `UNUserNotificationCenter`.
@MainActor
public protocol TaskNotificationCenter: AnyObject {
    /// Called for a click on a notification or on one of its buttons. The system is told that the response is done
    /// when it returns.
    var onResponse: (@MainActor (TaskNotificationResponse) async -> Void)? { get set }

    func authorization() async -> NotificationAuthorization
    /// Asks the user (the system shows its dialog once). Returns whether notifications are allowed.
    func requestAuthorization() async -> Bool
    /// Sets the titles of the buttons.
    func configureActions(_ strings: TaskNotificationStrings)
    /// Makes `reminders` the pending notifications of the app: the ones that are not in the list are removed.
    func replacePending(with reminders: [ScheduledReminder]) async
    /// The notifications that were delivered and are still in the notification center.
    func deliveredReminders() async -> [DeliveredReminder]
    func removeDelivered(_ reminders: [DeliveredReminder]) async
}
