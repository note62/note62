import SharedUI
import SwiftUI

/// The tabs of the right panel (docs/09), in the order of the icons in its bar.
enum InspectorTab: String, CaseIterable, Identifiable {
    case agent
    case backlinks
    case outline
    case tags
    case properties
    case info

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .agent: "Agent"
        case .backlinks: "Backlinks"
        case .outline: "Outline"
        case .tags: "Tags"
        case .properties: "Properties"
        case .info: "Info"
        }
    }

    var symbol: String {
        switch self {
        case .agent: "sparkles"
        case .backlinks: "link"
        case .outline: "list.bullet.indent"
        case .tags: "tag"
        case .properties: "list.bullet.rectangle"
        case .info: "info.circle"
        }
    }
}

extension InspectorTab {
    /// ⇧⌘A and ⌥⌘O: shows the panel on this tab, or hides it when it shows this tab already.
    func toggle(visible: Binding<Bool>, current: Binding<InspectorTab>) {
        if visible.wrappedValue && current.wrappedValue == self {
            visible.wrappedValue = false
        } else {
            current.wrappedValue = self
            visible.wrappedValue = true
        }
    }
}

extension FocusedValues {
    @Entry var inspectorTab: Binding<InspectorTab>?
}

/// The right panel (docs/09): its own bar with a row of icons, one for every tab (a click switches at once), the
/// button that hides the panel, and under the bar the tab with a small header of its own.
struct InspectorPanel: View {
    let session: VaultSession
    let agent: AgentPanelModel?
    @Binding var tab: InspectorTab
    let mode: ViewMode
    let host: PreviewHost
    /// Shows the notes with a tag (a search of the vault).
    let openTag: (String) -> Void
    let hide: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            bar
            content
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(chrome.chrome.opacity(0.5).background(chrome.background))
    }

    private var bar: some View {
        HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { item in
                InspectorTabButton(item: item, isSelected: tab == item) { tab = item }
            }
            Spacer(minLength: 0)
            HeaderIconButton(
                symbol: "sidebar.right", label: "Hide Right Panel", help: "Hide the right panel (⇧⌘A)", action: hide)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: WindowChrome.barHeight)
        .background { WindowDragArea() }
        .overlay(alignment: .bottom) { chrome.hairline.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Panel"))
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .agent:
            if let agent {
                AgentPanelView(model: agent, session: session)
            } else {
                Spacer()
            }
        case .backlinks:
            BacklinksPanel(session: session)
        case .outline:
            OutlinePanel(session: session, mode: mode, host: host)
        case .tags:
            TagsPanel(session: session, openTag: openTag)
        case .properties:
            PropertiesPanel(session: session)
        case .info:
            InfoPanel(session: session)
        }
    }
}

/// An icon of the bar of the right panel: muted, a hover tile, the selected one is the soft accent tile.
private struct InspectorTabButton: View {
    let item: InspectorTab
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: item.symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(isSelected ? chrome.accentText : (hovering ? chrome.text : chrome.muted))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(item.title)
        .accessibilityLabel(Text(item.title))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The small header of a tab: its title and, on the right, its actions.
struct PanelHeader<Actions: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var actions: () -> Actions
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .chromeFont(12.5, .semibold)
                .foregroundStyle(chrome.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            actions()
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 34)
    }
}

extension PanelHeader where Actions == EmptyView {
    init(title: LocalizedStringKey) {
        self.init(title: title) { EmptyView() }
    }
}

/// The small title of a group of rows in a tab.
struct PanelSectionTitle: View {
    let title: LocalizedStringKey
    var count: Int?
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if let count { Text(verbatim: String(count)).monospacedDigit() }
        }
        .chromeFont(11, .semibold)
        .foregroundStyle(chrome.muted)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A row of a tab: a hover tile, a click.
struct PanelRowStyle: ViewModifier {
    var isSelected = false
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
            )
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension View {
    func panelRow(isSelected: Bool = false) -> some View { modifier(PanelRowStyle(isSelected: isSelected)) }
}

extension VaultSession {
    /// A view, a list of tasks, an attachment or a diagram source is shown, not a note. The editor of the last note
    /// can still be alive under a list of tasks, but the cards that describe a note have nothing to say then.
    var showsNonNote: Bool { openAttachmentPath != nil || taskView != nil || openView != nil || openDiagram != nil }
}

/// What a card of a note says when it has no note: "Only for notes" while something else than a note is shown,
/// the pick-a-note hint when nothing is open.
struct PanelNoNote: View {
    let session: VaultSession

    var body: some View {
        if session.showsNonNote {
            PanelEmpty(
                symbol: "doc.text", title: "Only for notes",
                text: "This card describes a note. A view, a list of tasks, an attachment or a diagram file has none."
            )
        } else {
            PanelEmpty(symbol: "doc.text", title: "No note selected", text: "Pick a note in the sidebar.")
        }
    }
}

/// What a tab says when it has nothing to show.
struct PanelEmpty: View {
    let symbol: String
    let title: LocalizedStringKey
    var text: LocalizedStringKey?
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20, weight: .light)).foregroundStyle(chrome.faint)
            Text(title).chromeFont(12.5, .semibold).foregroundStyle(chrome.text)
            if let text {
                Text(text).chromeFont(12).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
