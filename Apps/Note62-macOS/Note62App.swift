import AgentKit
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
    @State private var appearance = AppearanceSetup.makeModel()
    @State private var mcp = McpServerSetup.makeModel()

    var body: some Scene {
        WindowGroup(id: WindowID.main) {
            RootView()
                .environment(appearance)
                .environment(mcp)
        }
        .defaultSize(width: 1100, height: 700)
        .commands { Note62Commands(appearance: appearance) }
        Settings {
            SettingsView()
                .environment(appearance)
                .environment(mcp)
        }
    }
}

enum WindowID {
    static let main = "main"
}

enum McpServerSetup {
    /// The MCP server of the app (docs/08); the token is kept in the Keychain.
    @MainActor static func makeModel() -> McpServerModel {
        McpServerModel(store: KeychainMCPTokenStore())
    }
}
