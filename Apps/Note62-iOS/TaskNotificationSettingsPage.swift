import SharedUI
import SwiftUI
import UIKit

/// Settings › Tasks, the Tasks pane of the Mac (docs/07): the badge of the app icon, the notifications of tasks, the
/// time for tasks without a time and the length of a snooze. A denied permission leads to the Settings.
struct TaskNotificationSettingsPage: View {
    @Environment(TaskNotificationService.self) private var service
    @Environment(AppIconBadge.self) private var badge
    @AppStorage(TaskBadgeSettings.appIconKey) private var showsBadge = TaskBadgeSettings.appIconByDefault
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var service = service
        CardForm {
            Section {
                Toggle("Badge on the app icon", isOn: $showsBadge)
                if showsBadge && badge.authorization == .denied {
                    Text("Badges are turned off for Note62 in Settings.")
                    openSettingsButton
                }
            } footer: {
                Text("Badge hint")
            }
            if service.authorization == .denied && service.preferences.enabled {
                Section {
                    Text("Notifications are turned off for Note62 in Settings.")
                    openSettingsButton
                }
            }
            Section {
                Toggle("Notify of tasks with a due date", isOn: $service.preferences.enabled)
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
        }
        .settingsPage("Tasks")
        // The user may come back from the Settings with the permission changed.
        .task(id: scenePhase) {
            await service.refreshAuthorization()
            await badge.refreshAuthorization()
        }
    }

    private var openSettingsButton: some View {
        ActionButton(title: "Open Settings") {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
        }
    }
}
