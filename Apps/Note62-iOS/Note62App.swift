import SharedUI
import SwiftUI

@main
struct Note62App: App {
    @State private var appearance = AppearanceModel(store: UserDefaultsAppearanceStore())

    init() {
        SyncBackgroundRefresh.register()
        // Made now: a button of a notification that launched the app is delivered right after the launch.
        _ = TaskNotifications.service
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appearance)
                .environment(TaskNotifications.service)
        }
        .commands { TabletCommands() }
    }
}
