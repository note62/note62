import SharedUI
import SwiftUI
import UIKit

/// The notifications of tasks on iOS (docs/07): one service for all windows and the background.
@MainActor
enum TaskNotifications {
    static let service: TaskNotificationService = {
        let service = TaskNotificationService.system()
        // The dialog of the permission can only be shown to an app in front.
        service.mayAskPermission = { UIApplication.shared.applicationState != .background }
        service.noteOpened = { SceneOpenedNotes.announce($0) }
        service.openForAction = { await openInBackground($0) }
        return service
    }()

    /// A button pressed while the app was not on the screen: there may be no window to open the vault, so it gets a
    /// model of its own, as the background synchronization does.
    private static func openInBackground(_ vaultID: UUID) async -> BackgroundVault? {
        guard UIApplication.shared.applicationState == .background else { return nil }
        let model = AppModelFactory.make()
        guard await model.open(recentID: vaultID), let session = model.session else {
            model.shutdown()
            return nil
        }
        return BackgroundVault(session: session) {
            // The changed task goes to the server with the next run.
            SyncBackgroundRefresh.schedule(for: session)
            model.shutdown()
        }
    }
}

/// What a window does for the notifications besides the shared `TaskNotificationsModifier`: the plan follows the app
/// (to the front and out of it) and a notification is shown in the window used last.
private struct SceneTaskNotifications: ViewModifier {
    let model: AppModel
    @Environment(TaskNotificationService.self) private var service
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .modifier(TaskNotificationsModifier(model: model, mayOpenVault: scenePhase == .active))
            .onChange(of: scenePhase, initial: true) {
                switch scenePhase {
                case .active:
                    if let session = model.session { service.activate(session) }
                    service.refresh()
                case .background:
                    planBeforeSuspension()
                default:
                    break
                }
            }
            .onChange(of: model.session.map(ObjectIdentifier.init)) {
                if scenePhase == .active, let session = model.session { service.activate(session) }
            }
    }

    /// What was just typed belongs to the plan: the note is written and indexed before the app is suspended.
    private func planBeforeSuspension() {
        model.session?.saveOpenNote()
        let time = BackgroundTime()
        Task {
            await service.replanFromDisk()
            time.end()
        }
    }
}

/// The time the system gives the app to finish something after it left the screen.
@MainActor
private final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init() {
        identifier = UIApplication.shared.beginBackgroundTask { [weak self] in self?.end() }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

extension View {
    /// The tasks of the vault in this window get notifications.
    func taskNotifications(for model: AppModel) -> some View {
        modifier(SceneTaskNotifications(model: model))
    }
}
