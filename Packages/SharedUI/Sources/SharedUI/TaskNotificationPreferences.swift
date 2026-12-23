import Foundation
import TasksKit

/// The settings of the task notifications (Settings, docs/09). They belong to the app, not to a vault.
public struct TaskNotificationPreferences: Sendable, Equatable {
    public static let defaultSnoozeMinutes = 60

    /// Notifications for tasks with a due date at all.
    public var enabled = true
    /// A task whose due date has no time reminds at `defaultTime`; off: it does not remind.
    public var notifyWithoutTime = true
    public var defaultTime = ReminderSettings.defaultTime
    public var snoozeMinutes = defaultSnoozeMinutes

    public init() {}

    private static let offeredSnoozeMinutes = [15, 30, 60, 120]

    /// The lengths a settings screen offers; the stored one is among them also when it is none of the usual ones.
    public var snoozeChoices: [Int] {
        let usual = Self.offeredSnoozeMinutes
        return usual.contains(snoozeMinutes) ? usual : (usual + [snoozeMinutes]).sorted()
    }

    /// ``defaultTime`` as a date of today, for a time picker.
    public var defaultTimeDate: Date {
        get {
            Calendar.current.date(
                bySettingHour: defaultTime.hour, minute: defaultTime.minute, second: 0, of: Date()) ?? Date()
        }
        set {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            guard let hour = parts.hour, let minute = parts.minute else { return }
            if let time = TaskTime(hour: hour, minute: minute) { defaultTime = time }
        }
    }

    /// The length of a snooze as a text ("1 h").
    public static func durationText(minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    /// What the planner needs.
    public var reminderSettings: ReminderSettings {
        ReminderSettings(defaultTime: notifyWithoutTime ? defaultTime : nil)
    }

    private enum Key {
        static let enabled = "taskNotifications.enabled"
        static let withoutTime = "taskNotifications.withoutTime"
        static let time = "taskNotifications.defaultTime"
        static let snooze = "taskNotifications.snoozeMinutes"
    }

    public static func load(from defaults: UserDefaults = .standard) -> TaskNotificationPreferences {
        var result = TaskNotificationPreferences()
        if defaults.object(forKey: Key.enabled) != nil { result.enabled = defaults.bool(forKey: Key.enabled) }
        if defaults.object(forKey: Key.withoutTime) != nil {
            result.notifyWithoutTime = defaults.bool(forKey: Key.withoutTime)
        }
        if let minutes = defaults.object(forKey: Key.time) as? Int, (0..<(24 * 60)).contains(minutes) {
            result.defaultTime = TaskTime(hour: minutes / 60, minute: minutes % 60) ?? result.defaultTime
        }
        if let minutes = defaults.object(forKey: Key.snooze) as? Int, minutes >= 1, minutes <= 24 * 60 {
            result.snoozeMinutes = minutes
        }
        return result
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Key.enabled)
        defaults.set(notifyWithoutTime, forKey: Key.withoutTime)
        defaults.set(defaultTime.hour * 60 + defaultTime.minute, forKey: Key.time)
        defaults.set(snoozeMinutes, forKey: Key.snooze)
    }
}
