import SwiftUI
import TasksKit

extension TaskNotificationService {
    /// The service with the real notification center, as the apps make it. Once, at launch: the center must be the
    /// delegate of the system before a button of a notification that launched the app is delivered.
    public static func system() -> TaskNotificationService {
        // Tests and previews that start the app executable without a bundle have no notification center.
        let center: any TaskNotificationCenter =
            Bundle.main.bundleIdentifier == nil ? SilentNotificationCenter() : UserNotificationsCenter()
        return TaskNotificationService(center: center, strings: { TaskNotificationStrings.localized() })
    }
}

extension TaskNotificationStrings {
    /// The titles of the buttons from the catalog of the app, with the length of the snooze that is set.
    @MainActor static func localized() -> TaskNotificationStrings {
        let snooze = TaskNotificationPreferences.durationText(
            minutes: TaskNotificationPreferences.load().snoozeMinutes)
        return TaskNotificationStrings(
            done: String(localized: "task.state.done", defaultValue: "Done"),
            snooze: String(localized: "Snooze for \(snooze)"),
            tomorrow: String(localized: "Tomorrow"))
    }
}

/// Used when the app runs without a bundle: nothing is shown.
@MainActor
private final class SilentNotificationCenter: TaskNotificationCenter {
    var onResponse: (@MainActor (TaskNotificationResponse) async -> Void)?
    func authorization() async -> NotificationAuthorization { .denied }
    func requestAuthorization() async -> Bool { false }
    func configureActions(_ strings: TaskNotificationStrings) {}
    func replacePending(with reminders: [ScheduledReminder], ofVaults vaults: Set<UUID>?) async {}
    func deliveredReminders() async -> [DeliveredReminder] { [] }
    func removeDelivered(_ reminders: [DeliveredReminder]) async {}
}

/// Hands the vault of a window to the service that plans the notifications, opens the vault a clicked notification
/// asks for and shows that a button did not change its task.
public struct TaskNotificationsModifier: ViewModifier {
    let model: AppModel
    /// Whether the window is on the screen (iOS): only then does it switch to the vault of a notification, and it is
    /// the window a click goes to. `nil` (the Mac): any window may open a vault.
    let isInFront: Bool?
    @Environment(TaskNotificationService.self) private var service
    @State private var attached: VaultSession?

    public init(model: AppModel, isInFront: Bool? = nil) {
        self.model = model
        self.isInFront = isInFront
    }

    public func body(content: Content) -> some View {
        content
            .onChange(of: model.session.map(ObjectIdentifier.init), initial: true) { _, _ in
                if let old = attached, old !== model.session { service.detach(old) }
                attached = model.session
                if isInFront == true, let session = model.session { service.activate(session) }
                if let session = model.session { service.attach(session) }
                Task { await openRequestedVault() }
            }
            .onChange(of: service.revision) { _, _ in Task { await openRequestedVault() } }
            .onChange(of: model.isOpening) { _, _ in Task { await openRequestedVault() } }
            .onChange(of: isInFront) { _, _ in
                if isInFront == true, let session = model.session { service.activate(session) }
                Task { await openRequestedVault() }
            }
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
    }

    /// A notification of a vault that is not open: the window opens it from the remembered vaults, one at a time.
    private func openRequestedVault() async {
        guard isInFront != false,
            let id = service.claimVaultToOpen(current: model.session, isOpening: model.isOpening)
        else { return }
        guard let recent = model.recents.first(where: { $0.id == id }) else {
            service.finishOpening(id, opened: false)
            return
        }
        await model.open(recent: recent)
        // A vault that did not open is not asked for again (the window shows the failure).
        service.finishOpening(id, opened: model.session?.vault.id == id)
    }
}
