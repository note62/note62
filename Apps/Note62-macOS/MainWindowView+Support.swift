import AgentKit
import AppKit
import SharedUI
import SwiftUI
import ThemeKit

extension EnvironmentValues {
    /// Shows a section of the sidebar for an action of the window: switches the docked panel, or opens the layer
    /// of a hidden one (`SidebarLayout.reveal`).
    @Entry var revealSidebarSection = EnvironmentAction<SidebarSection> { _ in }
}

/// The agent ends with the window, and also when the app quits (quitting does not close the windows first): the
/// history of the conversation is written before the app ends.
struct ShutdownOnQuit: ViewModifier {
    let agent: AgentPanelModel?

    func body(content: Content) -> some View {
        content
            .onDisappear { agent?.shutdown() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                agent?.shutdown()
            }
    }
}

extension MainWindowView {
    var revealAction: EnvironmentAction<SidebarSection> {
        EnvironmentAction { section in changeSidebar(restoresFocus: false) { $0.reveal(section) } }
    }

    /// `-N62Query <text>` fills the field of the panel that `-N62Overlay` opens (Debug builds, screenshots).
    static var debugQuery: String {
        #if DEBUG
        UserDefaults.standard.string(forKey: "N62Query") ?? ""
        #else
        ""
        #endif
    }

    static func modeTitle(_ mode: AppearanceMode) -> String {
        switch mode {
        case .system: String(localized: "Appearance: Follow System")
        case .light: String(localized: "Appearance: Light")
        case .dark: String(localized: "Appearance: Dark")
        }
    }
}
