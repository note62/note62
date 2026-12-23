import SharedUI
import SwiftUI

@main
struct Note62App: App {
    @State private var appearance = AppearanceModel(store: UserDefaultsAppearanceStore())

    init() {
        SyncBackgroundRefresh.register()
        // Copies of exported notes a run that ended with the share sheet open left behind (docs/04).
        TemporaryExports().removeLeftovers()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appearance)
        }
        .commands { TabletCommands() }
    }
}
