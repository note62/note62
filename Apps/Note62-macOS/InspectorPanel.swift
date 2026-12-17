import AppKit
import SharedUI
import SwiftUI
import TasksKit

/// The tabs of the right panel (docs/09), in the order of the icons in its bar.
enum InspectorTab: String, CaseIterable, Identifiable {
    case agent
    case outline
    case links
    case attachments
    case note

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .agent: "Agent"
        case .outline: "Outline"
        case .links: "Links"
        case .attachments: "Attachments"
        case .note: "Note"
        }
    }

    var symbol: AppIcon {
        switch self {
        case .agent: .agent
        case .outline: .outline
        case .links: .link
        case .attachments: .attachment
        case .note: .note
        }
    }
}

extension InspectorTab {
    /// ⇧⌘A, ⌥⌘O, ⌥⌘B, ⌥⌘A and ⌥⌘I: shows the panel on this tab, or hides it when it shows this tab
    /// already.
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
    let hide: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            bar
            content
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var bar: some View {
        HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { item in
                InspectorTabButton(item: item, isSelected: tab == item) { tab = item }
            }
            Spacer(minLength: 0)
            HeaderIconButton(
                symbol: .rightPanel, label: "Hide Right Panel", help: "Hide the right panel (⇧⌘A)", action: hide)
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
        case .outline:
            OutlinePanel(session: session, mode: mode, host: host)
        case .links:
            LinksPanel(session: session, mode: mode, host: host)
        case .attachments:
            AttachmentsPanel(session: session, mode: mode, host: host)
        case .note:
            NotePanel(session: session)
        }
    }
}

/// An icon of the bar of the right panel: muted, a hover tile, the selected one is the soft accent tile.
private struct InspectorTabButton: View {
    let item: InspectorTab
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.chrome) private var baseChrome

    /// The palette of the state of the row (docs/14): every foreground it draws holds on the tile of the state.
    private var chrome: ChromePalette { baseChrome.inState(selected: isSelected, hovering: hovering) }
    @State private var hovering = false

    var body: some View { content.stateChrome(chrome) }

    private var content: some View {
        Button(action: action) {
            AppIconView(item.symbol, size: 14.5)
                .foregroundStyle(
                    isSelected
                        ? chrome.parts.inspectorTabIconActive
                        : (hovering ? chrome.text : chrome.parts.inspectorTabIcon)
                )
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

/// A section of a tab: a title with the number of its rows that folds the rows away (a click on it, or on the arrow),
/// and a short text instead of the rows when there are none. Every section remembers on its own whether it is folded.
struct PanelSection<Trailing: View, Content: View>: View {
    let id: String
    let title: LocalizedStringKey
    var count: Int?
    var help: LocalizedStringKey?
    /// What is said when `count` is 0 (instead of the rows).
    var empty: LocalizedStringKey?
    /// Said instead of the rows whatever the count is (the index is not ready).
    var notice: LocalizedStringKey?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    @AppStorage private var folded: Bool
    @Environment(\.chrome) private var chrome

    init(
        id: String, title: LocalizedStringKey, count: Int? = nil, help: LocalizedStringKey? = nil,
        empty: LocalizedStringKey? = nil, notice: LocalizedStringKey? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing, @ViewBuilder content: @escaping () -> Content
    ) {
        self.id = id
        self.title = title
        self.count = count
        self.help = help
        self.empty = empty
        self.notice = notice
        self.trailing = trailing
        self.content = content
        _folded = AppStorage(wrappedValue: false, "N62PanelSectionFolded.\(id)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    folded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        AppIconView(folded ? .chevronRight : .chevronDown, size: 10)
                        Text(title)
                        if let count { Text(verbatim: CountText.number(count)).monospacedDigit() }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(help ?? "")
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(folded ? Text("Folded") : Text("Unfolded"))
                trailing()
            }
            .chromeFont(11, .semibold)
            .foregroundStyle(chrome.muted)
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.top, 10)
            .padding(.bottom, 4)
            if !folded {
                if let notice {
                    sectionText(notice)
                } else if let empty, let count, count < 1 {
                    sectionText(empty)
                } else {
                    content()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionText(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .chromeFont(12).foregroundStyle(chrome.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 4)
    }
}

extension PanelSection where Trailing == EmptyView {
    init(
        id: String, title: LocalizedStringKey, count: Int? = nil, help: LocalizedStringKey? = nil,
        empty: LocalizedStringKey? = nil, notice: LocalizedStringKey? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            id: id, title: title, count: count, help: help, empty: empty, notice: notice, trailing: { EmptyView() },
            content: content)
    }
}

/// A row of a section with a link: an icon, a title, a second line of smaller text and a number of places. Dimmed
/// when what it points to is missing.
struct PanelLinkRow: View {
    let icon: AppIcon
    let title: String
    var detail: String?
    var count = 1
    var isBroken = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 6) {
            AppIconView(isBroken ? .alert : icon, size: 12)
                .foregroundStyle(isBroken ? chrome.dangerText : chrome.muted)
            Text(title).lineLimit(1).truncationMode(.middle)
                .strikethrough(isBroken, color: chrome.dangerText)
            if let detail {
                Text(detail).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if count > 1 {
                Text(verbatim: "×" + CountText.number(count)).chromeFont(11).monospacedDigit()
                    .foregroundStyle(chrome.muted)
            }
        }
        .chromeFont(12.5, .medium)
        .foregroundStyle(isBroken ? chrome.muted : chrome.text)
        .frame(minHeight: 24, alignment: .leading)
        .panelRow()
    }
}

/// ⌥-click: the click goes to the place of the link in the note, not to its target.
@MainActor var optionIsDown: Bool { NSEvent.modifierFlags.contains(.option) }

/// Where a click that goes to a place in the note takes the editor and the preview.
@MainActor
func revealInNote(line: Int, session: VaultSession, mode: ViewMode, host: PreviewHost) {
    session.openNote?.editor.reveal(line: line)
    if mode != .editor { host.controller.scroll(toLine: Double(line)) }
}

/// A row of a tab: a hover tile, a click.
struct PanelRowStyle: ViewModifier {
    var isSelected = false
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .stateChrome(chrome.inState(selected: isSelected, hovering: hovering))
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
                symbol: .note, title: "Only for notes",
                text: "This card describes a note. A view, a list of tasks, an attachment or a diagram file has none."
            )
        } else {
            PanelEmpty(symbol: .note, title: "No note selected", text: "Pick a note in the sidebar.")
        }
    }
}

/// What a tab says when it has nothing to show.
struct PanelEmpty: View {
    let symbol: AppIcon
    let title: LocalizedStringKey
    var text: LocalizedStringKey?
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 6) {
            AppIconView(symbol, size: 22).foregroundStyle(chrome.faint)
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
