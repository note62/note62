import SharedUI
import SwiftUI

@main
struct Note62App: App {
    @State private var appearance = AppearanceModel.forDevice()

    init() {
        SyncBackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appearance)
        }
        .commands { TabletCommands() }
    }
}
