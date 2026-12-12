import SharedUI
import SwiftUI

/// The bar of the note under the tabs (docs/09): the path of the note (no back and forward arrows, ⌘[ and ⌘] and
/// the menu do that), and on the right the switch of the view mode, the "…" menu and the button of the right panel.
struct NoteBarView: View {
    static let height: CGFloat = 34

    let session: VaultSession
    @Binding var mode: ViewMode
    @Binding var agentPanelVisible: Bool
    @Binding var inspectorTab: InspectorTab
    let actions: NoteActions?
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 8) {
            BreadcrumbView(session: session)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            ViewModeSwitch(mode: $mode)
                .disabled(session.openNote == nil)
            moreMenu
            HeaderIconButton(
                symbol: "sidebar.right", label: agentPanelVisible ? "Hide Right Panel" : "Show Right Panel",
                help: "Show or hide the right panel (⇧⌘A)"
            ) {
                agentPanelVisible.toggle()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background { WindowDragArea() }
        .background(chrome.background)
        .accessibilityElement(children: .contain)
    }

    private var moreMenu: some View {
        Menu {
            Button("Back") { session.goBack() }.disabled(!session.canGoBack)
            Button("Forward") { session.goForward() }.disabled(!session.canGoForward)
            Divider()
            Button("Show Backlinks") {
                InspectorTab.backlinks.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            }
            .disabled(session.openNote == nil)
            Button("Show Outline") {
                InspectorTab.outline.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            }
            .disabled(session.openNote == nil)
            Divider()
            Button("Export as HTML…") { actions?.exportHTML() }.disabled(actions == nil)
            Button("Export as PDF…") { actions?.exportPDF() }.disabled(actions == nil)
            Button("Print…") { actions?.printNote() }.disabled(actions == nil)
        } label: {
            HeaderIcon(symbol: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("More")
        .accessibilityLabel(Text("More"))
    }
}

/// Editor, Side by Side and Preview as an icon-only segmented control, like the mode switch of the Claude desktop
/// app: a rounded track and the selected segment lifted from it. Every segment has a tooltip with its shortcut.
struct ViewModeSwitch: View {
    @Binding var mode: ViewMode
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered: ViewMode?

    private static let order: [ViewMode] = [.editor, .split, .preview]

    private func help(_ item: ViewMode) -> LocalizedStringKey {
        switch item {
        case .editor: "Editor"
        case .split: "Side by Side (⇧⌘E)"
        case .preview: "Preview (⌘E)"
        }
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Self.order) { item in
                Button {
                    mode = item
                } label: {
                    Image(systemName: item.symbol)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(mode == item ? chrome.text : (hovered == item ? chrome.text : chrome.muted))
                        .frame(width: 30, height: 22)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(chrome.background)
                                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
                .help(help(item))
                .accessibilityLabel(Text(item.title))
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(chrome.control))
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("View Mode"))
    }
}
