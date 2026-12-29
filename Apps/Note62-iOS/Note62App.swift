import SharedUI
import SwiftUI

@main
struct Note62App: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var appearance = AppearanceModel.forDevice()

    init() {
        SyncBackgroundRefresh.register()
        // Set now: the New Note button of a widget may be what launched the app.
        WidgetNewNoteIntent.run = {
            NoteLinkOpener.shared.performAction = NoteLinkWindows.perform
            NoteLinkOpener.shared.request(.newNote)
        }
        // The controls of Control Center, the same way.
        QuickCaptureIntent.run = {
            NoteLinkOpener.shared.performAction = NoteLinkWindows.perform
            switch $0 {
            case .newNote: NoteLinkOpener.shared.request(.newNote)
            case .newTask: NoteLinkOpener.shared.request(.newTask)
            }
        }
        // Made now: a button of a notification that launched the app is delivered right after the launch.
        _ = TaskNotifications.service
        TaskNotifications.service.tasksChanged = {
            await AppIconBadges.shared.updateInBackground(session: $0)
            await WidgetSnapshots.shared.updateInBackground(session: $0)
        }
        // Set now: a box of the widget may be what launched the app (iOS 27).
        CheckTaskIntent.takeOver = { await TaskCheckTakeover.takeOver(vault: $0) }
        // Copies of exported notes a run that ended with the share sheet open left behind (docs/04).
        TemporaryExports().removeLeftovers()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appearance)
                .environment(TaskNotifications.service)
                .environment(AppIconBadges.shared)
        }
        .commands { TabletCommands() }
    }
}
