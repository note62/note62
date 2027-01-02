import IndexKit
import SharedUI
import SwiftUI
import VaultKit

/// "Recent" as a column of the iPad.
struct RecentNotesColumn: View {
    let session: VaultSession
    /// The note was opened.
    let showNote: () -> Void

    var body: some View {
        RecentNotesRows(session: session, showNote: showNote)
            .navigationTitle("Recent")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// "Recent" (docs/09): the notes edited last, the newest first. In the column of the iPad and in Notes of the iPhone.
struct RecentNotesRows: View {
    let session: VaultSession
    /// The note was opened.
    let showNote: () -> Void
    /// The list is the screen itself (the phone layout), on the page; the column of the iPad is on the frame.
    var onPage = false
    @State private var list = RecentNotesList()
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.themePalette) private var palette

    private struct ReadKey: Equatable {
        let vault: ObjectIdentifier
        let revision: Int
        let state: IndexState
    }

    var body: some View {
        let rows = list.rows.map(session.shownRecentNotes)
        List {
            ForEach(rows ?? []) { note in
                RecentRow(
                    session: session, note: note, isSelected: session.openNotePath == note.path,
                    open: { open(note.path) })
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(onPage ? palette.background : palette.chrome))
        // A finger on the list holds the rows, as a moving pointer does.
        .onScrollPhaseChange { _, phase in list.hold(phase != .idle) }
        .onHover { list.hold($0) }
        .overlay { placeholder(rows) }
        .task(
            id: ReadKey(vault: ObjectIdentifier(session), revision: session.indexRevision, state: session.indexState)
        ) {
            list.update(await session.recentlyEditedNotes())
        }
    }

    @ViewBuilder private func placeholder(_ rows: [RecentlyEditedNote]?) -> some View {
        if rows?.isEmpty == false {
            EmptyView()
        } else if case .failed = session.indexState {
            ContentUnavailableView(
                "Recent notes cannot be read", icon: .alert,
                description: Text("The search index of this vault failed."))
        } else if rows == nil || session.indexState == .building {
            ProgressView()
        } else {
            ContentUnavailableView(
                "No recent notes", icon: .history, description: Text("Notes you edit appear here."))
        }
    }

    /// The same as a tap in the list of favorites.
    private func open(_ path: String) {
        session.openFromList(path, besideList: besideNote) { session.select(path) }
        showNote()
    }
}

/// One note: the icon, the name and, muted, the folder and the time of the edit (a locked note has no time, as in the
/// tree).
private struct RecentRow: View {
    let session: VaultSession
    let note: RecentlyEditedNote
    let isSelected: Bool
    let open: () -> Void
    @Environment(\.themePalette) private var palette

    private var item: TreeItem? { session.root.item(at: note.path) }
    private var name: String { item?.displayName ?? VaultPath.name(of: note.path) }

    private var detail: String {
        let folder = VaultPath.parent(of: note.path)
        let time = item?.isLocked == true ? "" : RecentNotesList.timeText(note.modified)
        return [folder, time].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                AppIconView(session.noteIcon(item?.favoriteIcon ?? .note, atPath: note.path))
                    .foregroundStyle(isSelected ? palette.accentText : palette.muted)
                    .iconColumn()
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: name)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .lineLimitForTextSize()
                    if !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(palette.rowMuted(isSelected: isSelected))
                            .lineLimitForTextSize()
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? palette.accentText : palette.text)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(RowBackground(selected: isSelected))
        .rowContextMenu(title: name, icon: session.noteIcon(.note, atPath: note.path)) {
            Button(action: open) {
                Label("Open", icon: .note)
            }
            PrintFileButton(session: session, path: note.path)
            Divider()
            Button {
                session.toggleFavorite(note.path)
            } label: {
                if session.isFavorite(note.path) {
                    Label("Remove from Favorites", icon: .favoriteFilled)
                } else {
                    Label("Add to Favorites", icon: .favorite)
                }
            }
            .disabled(!session.canChangeFavorites)
        }
    }
}
