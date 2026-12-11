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
    @State private var taskNotifications = TaskNotificationSetup.makeService()
    @State private var agentSettings = AgentSetup.makeSettings()

    var body: some Scene {
        WindowGroup(id: WindowID.main) {
            RootView()
                .environment(appearance)
                .environment(activeSync)
                .environment(taskNotifications)
                .environment(agentSettings)
        }
        .defaultSize(width: 1100, height: 700)
        .commands { Note62Commands(appearance: appearance) }
        Settings {
            SettingsView()
                .environment(appearance)
                .environment(activeSync)
                .environment(taskNotifications)
                .environment(agentSettings)
        }
    }
}

enum WindowID {
    static let main = "main"
}
