import AppKit
import SharedUI
import SwiftUI
import TasksKit

/// The notifications of tasks (docs/07, docs/09): the service that plans them for the open vaults and the
/// Tasks pane of the Settings window.
enum TaskNotificationSetup {
    /// The service with the real notification center. Made once, at launch: the center must be the delegate of
    /// the system before a button of a notification that launched the app is delivered.
    @MainActor static func makeService() -> TaskNotificationService {
        // Tests and previews that start the app executable without a bundle have no notification center.
        let center: any TaskNotificationCenter =
            Bundle.main.bundleIdentifier == nil ? SilentNotificationCenter() : UserNotificationsCenter()
        return TaskNotificationService(center: center, strings: { strings() })
    }

    @MainActor static func strings() -> TaskNotificationStrings {
        let snoozeMinutes = TaskNotificationPreferences.load().snoozeMinutes
        return TaskNotificationStrings(
            done: String(localized: "Done"),
            snooze: String(localized: "Snooze for \(durationText(minutes: snoozeMinutes))"),
            tomorrow: String(localized: "Tomorrow"))
    }

    static func durationText(minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

/// Used when the app runs without a bundle: nothing is shown.
@MainActor
private final class SilentNotificationCenter: TaskNotificationCenter {
    var onResponse: (@MainActor (TaskNotificationResponse) -> Void)?
    func authorization() async -> NotificationAuthorization { .denied }
    func requestAuthorization() async -> Bool { false }
    func configureActions(_ strings: TaskNotificationStrings) {}
    func replacePending(with reminders: [ScheduledReminder]) async {}
    func deliveredReminders() async -> [DeliveredReminder] { [] }
    func removeDelivered(_ reminders: [DeliveredReminder]) async {}
}

/// Hands the vault of a window to the service that plans the notifications.
private struct TaskNotificationsModifier: ViewModifier {
    let model: AppModel
    @Environment(TaskNotificationService.self) private var service
    @State private var attached: VaultSession?

    func body(content: Content) -> some View {
        content
            .onChange(of: model.session.map(ObjectIdentifier.init), initial: true) { _, _ in
                if let old = attached, old !== model.session { service.detach(old) }
                attached = model.session
                if let session = model.session { service.attach(session) }
                Task { await openRequestedVault() }
            }
            .onChange(of: service.revision) { _, _ in Task { await openRequestedVault() } }
            .onChange(of: model.isOpening) { _, _ in Task { await openRequestedVault() } }
            .onDisappear { if let session = attached { service.detach(session) } }
            // The window of the vault tells the user that the button of a notification did not change the task.
            .alert(
                "The task was not changed",
                isPresented: Binding(
                    get: { model.session.flatMap(service.failureToShow) != nil },
                    set: {
                        if !$0, let failure = model.session.flatMap(service.failureToShow) {
                            service.dismissActionFailure(failure.id)
                        }
                    }),
                presenting: model.session.flatMap(service.failureToShow)
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                service.refresh()
            }
    }

    /// A notification of a vault that is not open: the window opens it from the remembered vaults, one at a time.
    private func openRequestedVault() async {
        guard let id = service.vaultToOpen(current: model.session, isOpening: model.isOpening) else { return }
        guard let recent = model.recents.first(where: { $0.id == id }) else {
            service.discardWaiting(forVault: id)
            return
        }
        await model.open(recent: recent)
        // A vault that did not open is not asked for again (the window shows the failure).
        if model.session?.vault.id != id { service.discardWaiting(forVault: id) }
    }
}

extension View {
    /// The tasks of the vault in this window get notifications.
    func taskNotifications(for model: AppModel) -> some View {
        modifier(TaskNotificationsModifier(model: model))
    }
}

/// The Tasks pane: the switch of the notifications, the time for tasks without a time and the length of a snooze.
struct TaskSettingsView: View {
    @Environment(TaskNotificationService.self) private var service

    private static let snoozeChoices = [15, 30, 60, 120]

    var body: some View {
        @Bindable var service = service
        Form {
            Section {
                Toggle("Notify of tasks with a due date", isOn: $service.preferences.enabled)
                Toggle("Notify of tasks without a time", isOn: $service.preferences.notifyWithoutTime)
                    .disabled(!service.preferences.enabled)
                DatePicker(
                    "Time for tasks without a time", selection: timeBinding(service),
                    displayedComponents: .hourAndMinute
                )
                .disabled(!service.preferences.enabled || !service.preferences.notifyWithoutTime)
                Picker("Snooze for", selection: $service.preferences.snoozeMinutes) {
                    ForEach(snoozeOptions(service.preferences.snoozeMinutes), id: \.self) {
                        Text(TaskNotificationSetup.durationText(minutes: $0)).tag($0)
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
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private func snoozeOptions(_ current: Int) -> [Int] {
        Self.snoozeChoices.contains(current) ? Self.snoozeChoices : (Self.snoozeChoices + [current]).sorted()
    }

    private func timeBinding(_ service: TaskNotificationService) -> Binding<Date> {
        Binding(
            get: {
                let time = service.preferences.defaultTime
                return Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: Date())
                    ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                guard let hour = parts.hour, let minute = parts.minute else { return }
                if let time = TaskTime(hour: hour, minute: minute) { service.preferences.defaultTime = time }
            })
    }
}
