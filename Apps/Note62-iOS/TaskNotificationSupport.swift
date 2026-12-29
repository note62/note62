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
        service.openForAction = { await openWindowless($0) }
        service.changeWaits = { SyncBackgroundRefresh.schedule(for: $0) }
        service.sendChanges = { await send($0) }
        return service
    }()

    /// A button for a vault that no window shows: there may be no window at all, and the window of the user is not
    /// switched for a button. The vault gets a model of its own, as the background synchronization does.
    private static func openWindowless(_ vaultID: UUID) async -> BackgroundVault? {
        let model = AppModelFactory.make()
        model.remembersOpenedVaults = false
        guard await model.open(recentID: vaultID), let session = model.session else {
            model.shutdown()
            return nil
        }
        return BackgroundVault(session: session) { model.shutdown() }
    }

    /// Sends what a button changed, under background time. The refresh asked for before sends what is left when the
    /// time runs out.
    private static func send(_ session: VaultSession) async -> Bool {
        let time = AppBackgroundTime()
        defer { time.end() }
        return await session.sync?.sendWrittenChanges() ?? true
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
            .modifier(TaskNotificationsModifier(model: model, isInFront: scenePhase == .active))
            .onChange(of: scenePhase, initial: true) {
                switch scenePhase {
                case .active:
                    service.refresh()
                case .background:
                    planBeforeSuspension()
                default:
                    break
                }
            }
    }

    /// What was just typed belongs to the plan: the note is written and indexed before the app is suspended.
    private func planBeforeSuspension() {
        model.session?.saveOpenNote()
        let time = AppBackgroundTime()
        Task {
            await service.replanFromDisk()
            // Without taking the badge over: another window may be in front by now.
            if let session = model.session {
                await AppIconBadges.shared.updateInBackground(session: session)
                await WidgetSnapshots.shared.updateInBackground(session: session)
            }
            time.end()
        }
    }
}

/// The time the system gives the app to finish something after it left the screen.
@MainActor
final class AppBackgroundTime {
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
