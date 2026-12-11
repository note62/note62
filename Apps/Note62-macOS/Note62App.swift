import AgentKit
import EditorKit
import IndexKit
import IntelligenceKit
import LockKit
import MarkdownKit
import PreviewKit
import SharedUI
import SwiftUI
import SyncKit
import TasksKit
import ThemeKit
import VaultKit
import ViewsKit

@main
struct Note62App: App {
    @State private var appearance = AppearanceSetup.makeModel()
    @State private var activeSync = ActiveSync()

    var body: some Scene {
        WindowGroup(id: WindowID.main) {
            RootView()
                .environment(appearance)
                .environment(activeSync)
        }
        .defaultSize(width: 1100, height: 700)
        .commands { Note62Commands(appearance: appearance, activeSync: activeSync) }
        Window("Sync Conflicts", id: WindowID.conflicts) {
            ConflictsWindowView()
                .environment(appearance)
                .environment(activeSync)
        }
        .defaultSize(width: 1020, height: 640)
        Settings {
            SettingsView()
                .environment(appearance)
                .environment(activeSync)
        }
    }
}

enum WindowID {
    static let main = "main"
    static let conflicts = "conflicts"
}
