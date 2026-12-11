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
    var body: some Scene {
        WindowGroup(id: WindowID.main) {
            RootView()
        }
        .defaultSize(width: 1100, height: 700)
        .commands { Note62Commands() }
    }
}

enum WindowID {
    static let main = "main"
}
