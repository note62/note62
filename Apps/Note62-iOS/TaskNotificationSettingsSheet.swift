import SharedUI
import SwiftUI
import UIKit

/// The settings of the task notifications, the same as the Tasks pane of the Mac without the badges (docs/07): the
/// switch, the time for tasks without a time and the length of a snooze. A denied permission leads to the Settings.
struct TaskNotificationSettingsSheet: View {
    @Environment(TaskNotificationService.self) private var service
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette

    var body: some View {
        @Bindable var service = service
        NavigationStack {
            Form {
                if service.authorization == .denied && service.preferences.enabled {
                    Section {
                        Text("Notifications are turned off for Note62 in Settings.")
                        ActionButton(title: "Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        }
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
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Task Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            // The user may come back from the Settings with the permission changed.
            .task(id: scenePhase) { await service.refreshAuthorization() }
        }
    }
}
