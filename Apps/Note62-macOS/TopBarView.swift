import SharedUI
import SwiftUI

/// The top bar of the window (docs/09), 52 pt: logo, sidebar toggle, back and forward, the path of the note,
/// search, the view mode, the state of synchronization and the agent button.
struct TopBarView: View {
    let session: VaultSession
    @Binding var sidebarVisible: Bool
    @Binding var viewMode: ViewMode
    @Binding var agentPanelVisible: Bool
    @Binding var inspectorTab: InspectorTab
    @Binding var overlay: WindowOverlay?
    @Binding var isFullScreen: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 14) {
            Wordmark()
                .padding(.leading, isFullScreen ? 0 : 64)
            BarButton(
                symbol: "sidebar.left", label: sidebarVisible ? "Hide Sidebar" : "Show Sidebar",
                help: "Show or hide the sidebar (⌃⌘S)"
            ) {
                sidebarVisible.toggle()
            }
            HStack(spacing: 2) {
                BarButton(symbol: "chevron.backward", label: "Back", help: "Back (⌘[)") { session.goBack() }
                    .disabled(!session.canGoBack)
                BarButton(symbol: "chevron.forward", label: "Forward", help: "Forward (⌘])") { session.goForward() }
                    .disabled(!session.canGoForward)
            }
            .padding(.leading, 10)
            BreadcrumbView(session: session)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            SearchButton { overlay = .search }
            Spacer(minLength: 8)
            ViewModeSwitch(mode: $viewMode)
                .disabled(session.openNote == nil)
            SyncPill()
            AgentButton(isOn: agentPanelVisible && inspectorTab == .agent) {
                InspectorTab.agent.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: WindowChrome.barHeight)
        .background { WindowChrome(isFullScreen: $isFullScreen) }
        .background(chrome.chrome)
        .overlay(alignment: .bottom) { chrome.hairline.frame(height: 1) }
    }
}

/// The logo "N●te62": the official vector (`Brand/`), in the asset catalog with a variant for the dark appearance.
/// Its letters are 24 pt high, like in the design; the overlap of the letters and the dot is part of the drawing.
struct Wordmark: View {
    var body: some View {
        Image("Logo")
            .resizable()
            .scaledToFit()
            .frame(height: 144 * 24 / 140)
            .accessibilityLabel(Text(verbatim: "Note62"))
    }
}

/// A 30 pt icon button of the top bar.
struct BarButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var help: LocalizedStringKey?
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .chromeFont(14, .medium)
                .frame(width: 30, height: 30)
                .foregroundStyle(chrome.muted.opacity(isEnabled ? 1 : 0.4))
                .background(RoundedRectangle(cornerRadius: 7).fill(hovering && isEnabled ? chrome.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? label)
        .accessibilityLabel(Text(label))
    }
}

/// The search field of the top bar; a click (or ⌘K) opens the search of the vault.
private struct SearchButton: View {
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").chromeFont(13, .medium)
                Text("Search Vault").lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: "⌘K")
                    .chromeFont(11.5)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(chrome.border))
            }
            .chromeFont(13)
            .foregroundStyle(chrome.muted)
            .padding(.horizontal, 10)
            .frame(minWidth: 140, idealWidth: 240, maxWidth: 240)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9).fill(chrome.background))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(chrome.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Search in Vault… (⌘K)")
        .accessibilityLabel(Text("Search in Vault…"))
    }
}

/// Editor, Preview and Side by Side as a segmented control: the selected segment is a white tile.
struct ViewModeSwitch: View {
    @Binding var mode: ViewMode
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ViewMode.allCases) { item in
                Button {
                    mode = item
                } label: {
                    Text(item.title)
                        .chromeFont(12.5, mode == item ? .semibold : .medium)
                        .foregroundStyle(mode == item ? chrome.text : chrome.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(chrome.background)
                                    .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(chrome.control))
        .opacity(isEnabled ? 1 : 0.5)
        .help("Editor, preview or both (⌘E, ⇧⌘E)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("View Mode"))
    }
}

/// The state of synchronization. Sync does not exist yet (SyncKit has no service behind it), so the pill shows
/// that it is off; it turns green and says "Synchronized" when the sync lands.
private struct SyncPill: View {
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(chrome.faint).frame(width: 8, height: 8)
            Text("Sync Off").lineLimit(1)
        }
        .chromeFont(12.5, .medium)
        .foregroundStyle(chrome.muted)
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Capsule().fill(chrome.control))
        .help("Synchronization is not set up yet.")
        .accessibilityElement(children: .combine)
    }
}

/// The blue Agent button: it shows and hides the agent panel (⇧⌘A).
private struct AgentButton: View {
    let isOn: Bool
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "sparkle").chromeFont(13, .semibold)
                Text("Agent")
            }
            .chromeFont(13, .semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9).fill(chrome.accent))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show or hide the agent panel (⇧⌘A)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
