import AppKit
import IndexKit
import SharedUI
import SwiftUI
import VaultKit

/// The "Recent" section of the sidebar (docs/09): the notes edited last, the newest first. A click and the context
/// menu work as in Favorites.
struct RecentSection: View {
    let session: VaultSession
    @State private var list = RecentNotesList()
    /// The last movement of the pointer over the list, `nil` once it left: it holds the rows while it moves.
    @State private var pointerMoved: Date?
    @Environment(\.chrome) private var chrome
    @Environment(\.revealSidebarSection) private var revealSidebarSection

    /// How long a resting pointer still holds the rows: longer than it takes to aim and click.
    private static let pointerRest = Duration.seconds(2)

    private struct ReadKey: Equatable {
        let vault: ObjectIdentifier
        let revision: Int
        let state: IndexState
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task(
                id: ReadKey(
                    vault: ObjectIdentifier(session), revision: session.indexRevision, state: session.indexState)
            ) {
                list.update(await session.recentlyEditedNotes())
            }
            .onContinuousHover { phase in
                if case .active = phase { pointerMoved = Date() } else { pointerMoved = nil }
            }
            .task(id: pointerMoved) {
                guard pointerMoved != nil else { return list.hold(false) }
                list.hold(true)
                do { try await Task.sleep(for: Self.pointerRest) } catch { return }
                list.hold(false)
            }
    }

    @ViewBuilder private var content: some View {
        let rows = list.rows.map(session.shownRecentNotes)
        if let rows, !rows.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { note in
                        RecentRow(
                            session: session, note: note, isSelected: session.openNotePath == note.path,
                            reveal: { reveal(note.path) }, choose: { choose(note.path, inNewTab: $0) })
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        } else if case .failed = session.indexState {
            SidebarEmptyText(
                symbol: .alert, title: "Recent notes cannot be read", text: "The search index of this vault failed.")
        } else if rows == nil || session.indexState == .building {
            ProgressView().controlSize(.small).padding(20)
        } else {
            SidebarEmptyText(symbol: .history, title: "No recent notes", text: "Notes you edit appear here.")
        }
    }

    /// A click opens the note as in the tree; ⌥-click and ⌘-click open it in a new tab.
    private func choose(_ path: String, inNewTab: Bool) {
        if inNewTab {
            session.open(path, inNewTab: true)
            return
        }
        session.select(path)
    }

    private func reveal(_ path: String) {
        revealSidebarSection(.files)
        session.reveal(path)
    }
}

/// One note: the icon, the name, and under it, muted, the folder and the time of the edit. A locked note shows what
/// the tree shows: its name, the lock and the folder.
private struct RecentRow: View {
    let session: VaultSession
    let note: RecentlyEditedNote
    let isSelected: Bool
    let reveal: () -> Void
    let choose: (_ inNewTab: Bool) -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    private var item: TreeItem? { session.root.item(at: note.path) }

    private var detail: String {
        let folder = VaultPath.parent(of: note.path)
        let time = item?.isLocked == true ? "" : RecentNotesList.timeText(note.modified)
        return [folder, time].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var rowLabel: some View {
        HStack(spacing: 6) {
            AppIconView(session.noteIcon(item?.treeIcon ?? .note, atPath: note.path), size: 20)
                .foregroundStyle(isSelected ? chrome.accentText : chrome.muted)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: item?.displayName ?? VaultPath.name(of: note.path))
                    .chromeFont(12.5, isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? chrome.accentText : chrome.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !detail.isEmpty {
                    Text(verbatim: detail)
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
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        Button {
            choose(!NSEvent.modifierFlags.isDisjoint(with: [.command, .option]))
        } label: {
            rowLabel
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open") { choose(false) }
            Button("Open in New Tab") { choose(true) }
            Button("Show in Tree", action: reveal)
            PrintFileButton(session: session, path: note.path)
            Divider()
            Button(session.isFavorite(note.path) ? "Remove from Favorites" : "Add to Favorites") {
                session.toggleFavorite(note.path)
            }
            .disabled(!session.canChangeFavorites)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
