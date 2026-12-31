import SharedUI
import SwiftUI
import VaultKit

/// The bar of the note under the tabs (docs/09): the path of the note (no back and forward arrows, ⌘[ and ⌘] and
/// the menu do that), and on the right the menu "…" of the note and the switch of the view mode.
struct NoteBarView: View {
    static let height: CGFloat = 34

    let session: VaultSession
    @Binding var mode: ViewMode
    @Environment(\.windowPalettes) private var palettes
    @Environment(\.lockFlowBinding) private var lockFlow
    @Environment(\.itemActions) private var itemActions
    @Environment(\.windowNoteActions) private var noteActions

    /// The bar belongs to the page under it (docs/09): the colors of the note surface, not of the frame.
    private var chrome: ChromePalette { palettes.palette(for: .noteBar(session.columnContent)) }

    private var showsModes: Bool {
        session.openNote != nil && session.taskView == nil && session.openView == nil
            && session.openAttachmentPath == nil
    }

    var body: some View {
        HStack(spacing: 8) {
            BreadcrumbView(session: session)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            // Only a note has modes: not the tasks, a view, an attachment or an empty tab.
            if showsModes {
                favoriteButton
                NoteHistoryButton(session: session)
                noteMenu
                ViewModeSwitch(mode: $mode)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background { WindowDragArea() }
        .background(chrome.areaBackground)
        .environment(\.chrome, chrome)
        .accessibilityElement(children: .contain)
    }

    /// The star of the open note (docs/09): empty when the note is not a favorite, filled in the accent color when it
    /// is. The same action is in the menu "…", the menu of the tree and the palette.
    @ViewBuilder private var favoriteButton: some View {
        if let path = session.openNotePath, session.canFavorite(path) {
            let isFavorite = session.isFavorite(path)
            let label: LocalizedStringKey = isFavorite ? "Remove from Favorites" : "Add to Favorites"
            Button {
                session.toggleFavorite(path)
            } label: {
                AppIconView(isFavorite ? .favoriteFilled : .favorite, size: 14.5)
                    .foregroundStyle(isFavorite ? chrome.accent : chrome.muted)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!session.canChangeFavorites)
            .help(label)
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(isFavorite ? .isSelected : [])
        }
    }

    /// The menu "…" of the open note: its actions (`NoteActionList`: rename, move, password protection, export to
    /// a PDF, move to the trash). A protected note also shows a lock (docs/16).
    @ViewBuilder private var noteMenu: some View {
        if let path = session.openNotePath {
            let actions = NoteActionList(
                session: session, items: itemActions, lockFlow: lockFlow, exportPDF: noteActions?.exportPDF,
                exportDOCX: noteActions?.exportDOCX
            ).actions(for: path)
            let isProtected = LockedNoteName.isLocked(VaultPath.name(of: path))
            if isProtected {
                AppIconView(.lock, size: 12)
                    .foregroundStyle(chrome.muted)
                    .help("Password protected note")
                    .accessibilityLabel(Text("Password protected note"))
            }
            Menu {
                NoteActionButtons(actions: actions, place: .noteMenu)
            } label: {
                HeaderIcon(symbol: .more)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help("Note Actions")
            .accessibilityLabel(Text("Note Actions"))
        }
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
        case .editor: "Editor (⌘E, ⇧⌘E)"
        case .split: "Side by Side (⇧⌘E)"
        case .preview: "Preview (⌘E)"
        }
    }

    var body: some View {
        let colors = chrome.segments
        HStack(spacing: 1) {
            ForEach(Self.order) { item in
                Button {
                    mode = item
                } label: {
                    AppIconView(item.symbol, size: 13)
                        .foregroundStyle(
                            mode == item
                                ? colors.selectedLabel : (hovered == item ? colors.hoveredLabel : colors.label)
                        )
                        .frame(width: 30, height: 22)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(colors.selected)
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
        .background(RoundedRectangle(cornerRadius: 8).fill(colors.track))
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("View Mode"))
    }
}
