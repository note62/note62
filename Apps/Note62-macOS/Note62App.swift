import AgentKit
import AppKit
import EditorKit
import IndexKit
import IntelligenceKit
import LockKit
import MCPKit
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
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appearance = AppearanceSetup.shared
    @State private var mcp = McpServerSetup.model
    @State private var activeSync = ActiveSync()
    @State private var taskNotifications = TaskNotifications.service
    @State private var agentSettings = AgentSetup.settings
    @State private var updater = AppUpdater()
    @State private var support = SupportSetup.makeModel()

    var body: some Scene {
        WindowGroup(id: WindowID.main) {
            MainWindowRoot()
                // An open window takes the file or link from outside, so the system opens no new one (#801).
                .handlesExternalEvents(preferring: [], allowing: ["*"])
                .modifier(OpenSettingsHandoff())
                .environment(appearance)
                .environment(mcp)
                .environment(activeSync)
                .environment(taskNotifications)
                .environment(agentSettings)
                .environment(support)
                .task {
                    support.noteLaunch()
                    WindowAppearanceController.shared.start(model: appearance)
                    DockIconController.shared.start(model: appearance)
                    MenuBarController.shared.start(appearance: appearance)
                }
        }
        .defaultSize(width: 1100, height: 700)
        // A file or link from outside is taken by a window that is open (the delegate shows it there); the system
        // opens a new window only when there is none (#801).
        .handlesExternalEvents(matching: ["*"])
        .commands {
            Note62Commands(appearance: appearance, activeSync: activeSync)
            AboutCommands()
            SupportCommands(model: support)
            UpdateCommands(updater: updater)
        }
        Window("Sync Conflicts", id: WindowID.conflicts) {
            ConflictsWindowView()
                .environment(appearance)
                .environment(activeSync)
        }
        .defaultSize(width: 1020, height: 640)
        Window("About Note62", id: WindowID.about) {
            AboutWindowView().environment(appearance).environment(support)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .windowResizability(.contentSize)
        Window("Licenses", id: WindowID.licenses) {
            LicensesWindowView().environment(appearance)
        }
        .defaultSize(width: 640, height: 520)
        Settings {
            SettingsView()
                .environment(appearance)
                .environment(mcp)
                .environment(activeSync)
                .environment(taskNotifications)
                .environment(agentSettings)
                .environment(support)
        }
        .windowResizability(.contentSize)
    }
}

/// Hands the `openSettings` action of the scene to the icon in the menu bar, which has no view of its own.
private struct OpenSettingsHandoff: ViewModifier {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            MenuBarController.shared.openSettings = { openSettings() }
            MenuBarController.shared.openMainWindow = { openWindow(id: WindowID.main) }
        }
    }
}

enum WindowID {
    static let main = "main"
    static let conflicts = "conflicts"
    static let about = "about"
    static let licenses = "licenses"
}

enum McpServerSetup {
    /// The MCP server of the app (docs/08), one for all windows and for the start at login.
    @MainActor static let model = makeModel()

    /// The token is kept in the Keychain.
    @MainActor private static func makeModel() -> McpServerModel {
        let model = makeStoredModel()
        model.modelWithoutWindow = { await MenuBarController.shared.modelWithoutWindow() }
        // The bridge for agents that cannot connect over HTTP: only the direct version bundles it and starts agents.
        if BuildFlavor.isDirect {
            model.bridgeExecutable = Bundle.main.url(forAuxiliaryExecutable: "note62-mcp-bridge")
        }
        return model
    }

    @MainActor private static func makeStoredModel() -> McpServerModel {
        #if DEBUG
        // Screenshots and automation: `-N62McpToken <text>` keeps a fixed token in memory instead of the Keychain,
        // and `-N62McpEnabled YES` turns the server on for that run.
        if let token = UserDefaults.standard.string(forKey: "N62McpToken") {
            let model = McpServerModel(store: InMemoryMCPTokenStore(token))
            if UserDefaults.standard.bool(forKey: "N62McpEnabled") { model.setEnabled(true) }
            return model
        }
        #endif
        return McpServerModel(store: KeychainMCPTokenStore(), clientStores: KeychainMcpClientTokenStores())
    }
}
