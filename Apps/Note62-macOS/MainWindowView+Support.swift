import AgentKit
import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// What the middle column shows, for closing the sidebar layer when it changes.
struct SidebarContentKey: Equatable {
    let tab: UUID?
    let path: String?
    let view: ViewTarget?
    let attachment: String?
    /// The card of a file from outside the vault (it lies over the tab, so the fields above do not change).
    let externalFile: UUID?
}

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

    /// The item the middle column shows; it changes when a note, a view or an attachment is opened (not when only
    /// the caret line of the note changes).
    var contentKey: SidebarContentKey {
        let tab = session.tabs.first { $0.id == session.activeTabID }
        return SidebarContentKey(
            tab: session.activeTabID, path: tab?.path, view: tab?.view, attachment: session.openAttachmentPath,
            externalFile: session.externalFile?.id)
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
