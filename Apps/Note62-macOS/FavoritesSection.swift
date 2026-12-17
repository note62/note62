import AppKit
import SharedUI
import SwiftUI
import UniformTypeIdentifiers
import VaultKit

/// A favorite dragged to another place of the list. Its own content type (exported in the Info.plist), so that a
/// drop on the tree (`DraggedItem`, plain JSON, which moves files), also in another window, does not accept it.
struct DraggedFavorite: Codable, Transferable {
    let path: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .favoriteRow)
    }
}

extension UTType {
    static let favoriteRow = UTType(exportedAs: "com.note62.app.favorite-row", conformingTo: .data)
}

/// The "Favorites" section of the sidebar (docs/09): the notes marked with the star, in the order the user made by
/// dragging or sorted by name or by the last change. A click opens the note as in the tree, ⌘-click in a new tab.
struct FavoritesSection: View {
    let session: VaultSession
    @AppStorage("favoritesSort") private var sortRaw = FavoriteOrder.custom.rawValue
    @State private var modified: [String: Date] = [:]
    @Environment(\.chrome) private var chrome
    @Environment(\.revealSidebarSection) private var revealSidebarSection

    private var order: FavoriteOrder { FavoriteOrder(rawValue: sortRaw) ?? .custom }

    /// What the times of the files depend on: they are read again when the list, the files or the order change.
    private struct ModifiedKey: Equatable {
        let paths: [String]
        let revision: Int
        let order: FavoriteOrder
    }

    var body: some View {
        VStack(spacing: 0) {
            content
            // Also when the list is empty: the removal of the last favorite may be the change that failed.
            if case .writeFailed? = session.favoritesProblem {
                Label("The favorites could not be saved.", icon: .alert)
                    .font(.caption)
                    .foregroundStyle(chrome.muted)
                    .padding(6)
            }
        }
        // Another window or a program may have written the file since the section was last shown.
        .task { await session.refreshFavorites() }
        .task(id: ModifiedKey(paths: session.favoritePaths, revision: session.indexRevision, order: order)) {
            modified = order == .modified ? await session.modifiedDates(of: session.favoritePaths) : [:]
        }
    }

    @ViewBuilder private var content: some View {
        if case .unreadable? = session.favoritesProblem {
            SidebarEmptyText(
                symbol: .alert, title: "The favorites cannot be read",
                text: "The list of favorites of this vault is damaged or newer than this app. It was left as it is."
            )
        } else if session.favoritePaths.isEmpty {
            SidebarEmptyText(
                symbol: .favorite, title: "No favorites",
                text: "Add a note with the star at the top right of the note.")
        } else {
            list
        }
    }

    private var list: some View {
        let paths = session.sortedFavorites(by: order, modified: modified)
        let custom = order == .custom
        return VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(paths, id: \.self) { path in
                        FavoriteRow(
                            session: session, path: path, isSelected: session.openNotePath == path,
                            reveal: { reveal(path) }, choose: { choose(path, inNewTab: $0) }
                        )
                        .draggable(DraggedFavorite(path: path)) { Text(verbatim: path) }
                        .dropDestination(for: DraggedFavorite.self) { items, _ in
                            guard custom, let item = items.first else { return false }
                            session.moveFavorite(item.path, before: path)
                            return true
                        }
                    }
                    // The space below the last row: a favorite dropped there goes to the end.
                    Color.clear.frame(height: 24)
                        .dropDestination(for: DraggedFavorite.self) { items, _ in
                            guard custom, let item = items.first else { return false }
                            session.moveFavorite(item.path, before: nil)
                            return true
                        }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        }
    }

    /// A click opens the note as in the tree; ⌘-click opens it in a new tab.
    private func choose(_ path: String, inNewTab: Bool) {
        if inNewTab {
            if session.root.item(at: path)?.opensInEditor == true { session.open(path, inNewTab: true) }
            return
        }
        session.select(path)
    }

    private func reveal(_ path: String) {
        revealSidebarSection(.files)
        session.reveal(path)
    }
}

/// One favorite: the icon of the kind of the file and the name, and under it, muted, the folder (nothing for the
/// root of the vault). Locked notes show the lock and open through the unlocking, as in the tree.
private struct FavoriteRow: View {
    let session: VaultSession
    let path: String
    let isSelected: Bool
    let reveal: () -> Void
    let choose: (_ inNewTab: Bool) -> Void
    @Environment(\.chrome) private var baseChrome

    /// The palette of the state of the row (docs/14): every foreground it draws holds on the tile of the state.
    private var chrome: ChromePalette { baseChrome.inState(selected: isSelected, hovering: hovering) }
    @State private var hovering = false

    private var item: TreeItem? { session.root.item(at: path) }
    private var folder: String { VaultPath.parent(of: path) }

    var body: some View { content.stateChrome(chrome) }

    private var content: some View {
        HStack(spacing: 6) {
            // As tall as the two lines of text (name and folder), centered against them.
            AppIconView(item.map(SidebarRow.symbol(for:)) ?? .note, size: 20)
                .foregroundStyle(isSelected ? chrome.accentText : chrome.muted)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(item?.displayName ?? VaultPath.name(of: path))
                    .chromeFont(12.5, isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? chrome.accentText : chrome.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !folder.isEmpty {
                    Text(verbatim: folder)
                        .chromeFont(11)
                        .foregroundStyle(chrome.muted)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        // The same height with and without the folder line, so that the list keeps one rhythm.
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture { choose(NSEvent.modifierFlags.contains(.command)) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open") { choose(false) }
            if item?.opensInEditor == true { Button("Open in New Tab") { choose(true) } }
            Button("Show in Tree", action: reveal)
            Divider()
            Button("Remove from Favorites") { session.setFavorite(path, false) }
                .disabled(!session.canChangeFavorites)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { choose(false) }
    }
}
