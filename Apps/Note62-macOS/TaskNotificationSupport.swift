import AppKit
import SharedUI
import SwiftUI

/// Hands the vault of a window to the service that plans the notifications.
extension View {
    /// The tasks of the vault in this window get notifications.
    func taskNotifications(for model: AppModel) -> some View {
        modifier(TaskNotificationsModifier(model: model))
            .modifier(RefreshNotificationsOnActivation())
    }
}

/// The plan is made again when the app comes to the front (the permission may have changed meanwhile).
private struct RefreshNotificationsOnActivation: ViewModifier {
    @Environment(TaskNotificationService.self) private var service

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            service.refresh()
        }
    }
}

/// The Tasks pane: the switch of the notifications, the time for tasks without a time and the length of a snooze.
struct TaskSettingsView: View {
    @Environment(TaskNotificationService.self) private var service
    @AppStorage(TaskBadgeSettings.dockKey) private var dockBadge = TaskBadgeSettings.dockByDefault
    @AppStorage(TaskBadgeSettings.menuBarKey) private var menuBarBadge = TaskBadgeSettings.menuBarByDefault
    @AppStorage(CaptureDesk.iconEnabledKey) private var menuBarIcon = CaptureDesk.iconEnabledByDefault

    var body: some View {
        @Bindable var service = service
        SettingsForm {
            Section {
                Toggle("Notify of tasks with a due date", isOn: $service.preferences.enabled)
                Toggle("Badge on the Dock icon", isOn: $dockBadge)
                Toggle("Badge on the menu bar icon", isOn: $menuBarBadge)
                    .disabled(!menuBarIcon)
                if !menuBarIcon {
                    Text("The menu bar icon is turned off in Appearance settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Notify of tasks without a time", isOn: $service.preferences.notifyWithoutTime)
                    .disabled(!service.preferences.enabled)
                DatePicker(
                    "Time for tasks without a time", selection: $service.preferences.defaultTimeDate,
                    displayedComponents: .hourAndMinute
                )
                .disabled(!service.preferences.enabled || !service.preferences.notifyWithoutTime)
                Picker("Snooze for", selection: $service.preferences.snoozeMinutes) {
                    ForEach(service.preferences.snoozeChoices, id: \.self) {
                        Text(TaskNotificationPreferences.durationText(minutes: $0)).tag($0)
                    }
                }
                .disabled(!service.preferences.enabled)
            } footer: {
                Text("Notification hint")
            }
            if service.authorization == .denied && service.preferences.enabled {
                Section {
                    Text("Notifications are turned off for Note62 in System Settings.")
                    Button("Open System Settings") {
                        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
                        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
