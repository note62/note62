import SharedUI
import SwiftUI

/// The window with a vault: sidebar | note | agent panel.
///
/// `NavigationSplitView` (sidebar + detail) with an `inspector` for the agent panel is the SwiftUI form of the
/// three column `NSSplitViewController` from docs/09-gui.md: AppKit's split view controller sits underneath
/// (unified toolbar, sidebar toggle, column widths, state restoration), and the same code carries over to iPad.
struct MainWindowView: View {
    let session: VaultSession
    let model: AppModel
    @Binding var agentPanelVisible: Bool
    @Binding var viewMode: ViewMode
    @State private var host = PreviewHost()

    var body: some View {
        NavigationSplitView {
            SidebarView(session: session, model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 400)
        } detail: {
            NoteDetailView(session: session, mode: viewMode, host: host)
                .onAppear { host.showEditor = { viewMode = .editor } }
                .inspector(isPresented: $agentPanelVisible) {
                    AgentPanelPlaceholder()
                        .inspectorColumnWidth(min: 280, ideal: 340, max: 480)
                }
                .navigationTitle(session.vault.name)
                .toolbar(removing: .title)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        BreadcrumbView(session: session)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        SaveStatusView(status: session.openNote?.status)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Picker("View Mode", selection: $viewMode) {
                            ForEach(ViewMode.allCases) { mode in
                                Label(mode.title, systemImage: mode.symbol).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                        .disabled(session.openNote == nil)
                        .help("Editor, preview or both (⌘E, ⇧⌘E)")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            agentPanelVisible.toggle()
                        } label: {
                            Label("Agent Panel", systemImage: "sidebar.trailing")
                        }
                        .help("Show or hide the agent panel (⇧⌘A)")
                    }
                }
        }
    }
}

/// Path to the open note in the toolbar; a click on a folder opens it in the sidebar.
struct BreadcrumbView: View {
    let session: VaultSession

    var body: some View {
        let crumbs = session.breadcrumb
        HStack(spacing: 4) {
            if crumbs.isEmpty {
                Text(session.vault.name).foregroundStyle(.secondary)
            }
            ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                if index == crumbs.count - 1 {
                    Text((crumb.name as NSString).deletingPathExtension).fontWeight(.medium)
                } else {
                    Button(crumb.name) { session.revealFolder(crumb.path) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .contain)
    }
}

/// Placeholder of the right panel; the agent, backlinks and outline come in later tasks.
struct AgentPanelPlaceholder: View {
    var body: some View {
        ContentUnavailableView(
            "Agent",
            systemImage: "sparkles",
            description: Text("The agent panel will appear here.")
        )
    }
}
