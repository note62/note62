import SharedUI
import SwiftUI
import VaultKit

extension EnvironmentValues {
    /// The rows of notes have swipe actions. Off in the phone layout, where a finger to the side changes the screen; the
    /// long press has all of them.
    @Entry var rowsHaveSwipes = true
}

/// The row of a note or a file in a list, with its swipes and menu: the list of the notes of a folder and, on the
/// phone, the first screen (docs/09).
struct NoteRow: View {
    let session: VaultSession
    let note: TreeItem
    /// Shows what was opened (in a narrow window the columns are a stack).
    let showNote: () -> Void
    let showHistory: (String) -> Void
    /// The level of the row in the tree, which indents it under its folder; nil in a flat list.
    var depth: Int?
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.selectNote) private var selectNote
    @Environment(\.rowsHaveSwipes) private var hasSwipes
    @Environment(NotesDialogsModel.self) private var dialogs: NotesDialogsModel?
    @Environment(AppearanceModel.self) private var appearance
    @ScaledMetric(relativeTo: .body) private var treeHeight = TreeRowMetrics.height

    /// Swipe actions are drawn beside the row, not on the gradient behind it.
    private var page: ThemePalette { palette.scoped(to: .page) }

    var body: some View {
        row(note)
    }

    private func row(_ note: TreeItem) -> some View {
        let selected = session.openNotePath == note.id
        // Only the tree dims; a flat list shows notes of any folder alike.
        let dimmed = depth != nil && session.folderStyle(appearance.settings).isDimmed(note.id)
        return Button {
            open()
        } label: {
            HStack(spacing: 8) {
                if let depth { TreeIndent(depth: depth) }
                AppIconView(session.noteIcon(note.treeIcon, atPath: note.id))
                    .foregroundStyle(selected ? palette.accentText : palette.dimColor(dimmed) ?? palette.muted)
                    .iconColumn()
                Text(verbatim: note.displayName)
                    .fontWeight(selected ? .semibold : .regular)
                    .lineLimitForTextSize()
                if session.isReadableInProtected(note) {
                    AppIconView(.unlock, size: 12)
                        .foregroundStyle(palette.rowMuted(isSelected: selected))
                        .accessibilityLabel(Text("Not encrypted"))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: depth == nil ? 44 : treeHeight, alignment: .leading)
            .padding(.horizontal, TreeRowMetrics.inset)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? palette.accentText : palette.dimColor(dimmed) ?? palette.text)
        .opacity(palette.dimOpacity(dimmed))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(RowBackground(selected: selected))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { if hasSwipes { trailingSwipe(note) } }
        .swipeActions(edge: .leading) { if hasSwipes { favoriteButton(note.id).tint(page.accent) } }
        .rowContextMenu(title: note.treeTitle, icon: session.noteIcon(note.treeIcon, atPath: note.id)) {
            noteMenu(note)
        }
        .modifier(NoteDrag(vault: session.vault.id, path: note.id, icon: session.noteIcon(.note, atPath: note.id)))
    }

    /// A note or a file the editor shows opens beside or over the list; the others open in Quick Look, like a
    /// link to them.
    private func open() {
        guard note.opensInEditor else {
            session.attachmentOpener?(note.id)
            return
        }
        session.openFromList(note.id, besideList: besideNote) { session.select(note.id) }
        showNote()
    }

    /// Swipe to the left: the trash, move, archive.
    @ViewBuilder private func trailingSwipe(_ note: TreeItem) -> some View {
        Button(role: .destructive) {
            actions.trash(note.id)
        } label: {
            Label("Move to Trash", icon: .trash)
        }
        .tint(page.danger)
        Button {
            actions.move(note.id)
        } label: {
            Label("Move…", icon: .folder)
        }
        .tint(page.accent)
        if actions.showsArchive(note.id) {
            Button {
                actions.archive(note.id)
            } label: {
                Label("Move to Archive", icon: .archive)
            }
            .tint(page.muted)
        }
    }

    /// The actions of a note (long press).
    @ViewBuilder private func noteMenu(_ note: TreeItem) -> some View {
        if NoteWindows.isAvailable, note.opensInEditor {
            Button {
                NoteWindows.open(SceneRestoration(vaultID: session.vault.id, notePath: note.id))
            } label: {
                Label("Open in New Window", icon: .openWindow)
            }
        }
        favoriteButton(note.id)
        ProtectReadableButton(session: session, path: note.id) { actions.fail($0) }
        PrintFileButton(session: session, path: note.id)
        if let dialogs, session.canSaveAsTemplate(note.id) {
            Button {
                dialogs.newItem = session.saveAsTemplateModel(for: note.id)
            } label: {
                Label("Save as Template…", icon: .noteAdd)
            }
        }
        if let selectNote {
            Button {
                selectNote.run(note.id)
            } label: {
                Label("Select", icon: .checkSquare)
            }
        }
        Button {
            actions.rename(note.id)
        } label: {
            Label("Rename…", icon: .edit)
        }
        Button {
            actions.move(note.id)
        } label: {
            Label("Move…", icon: .folder)
        }
        if actions.showsArchive(note.id) {
            Button {
                actions.archive(note.id)
            } label: {
                Label("Move to Archive", icon: .archive)
            }
        }
        if !note.isLocked, session.canCopyLink(note.id) {
            Button {
                actions.copyLink(note.id)
            } label: {
                Label("Copy Link", icon: .link)
            }
        }
        if session.offersHistory(for: note.id) {
            Button {
                showHistory(note.id)
            } label: {
                Label("Version History…", icon: .history)
            }
        }
        Divider()
        // A diagram or data file is not protected on its own, only with its folder.
        if note.kind == .note {
            protectionButton(note)
            Divider()
        }
        if session.offersCompletedTaskCleanup(note.id) {
            CompletedTasksButton(session: session, path: note.id) { actions.deleteCompletedTasks(note.id) }
        }
        Button(role: .destructive) {
            actions.trash(note.id)
        } label: {
            Label("Move to Trash", icon: .trash)
        }
    }

    @ViewBuilder private func favoriteButton(_ path: String) -> some View {
        let favorite = session.isFavorite(path)
        Button {
            session.toggleFavorite(path)
        } label: {
            Label(
                favorite ? "Remove from Favorites" : "Add to Favorites",
                icon: favorite ? .favoriteFilled : .favorite)
        }
        .disabled(!session.canChangeFavorites)
    }

    /// Protect a note with a password, or remove the protection (which needs the notes unlocked, as on the Mac).
    @ViewBuilder private func protectionButton(_ note: TreeItem) -> some View {
        if note.isLocked {
            Button {
                actions.lock(.unlockForGood(path: note.id, isFolder: false))
            } label: {
                Label("Remove Password Protection…", icon: .unlock)
            }
            .disabled(session.locks.state != .unlocked)
        } else {
            Button {
                actions.lock(.lock(path: note.id, isFolder: false))
            } label: {
                Label("Protect with Password…", icon: .lock)
            }
        }
    }
}

/// The space before a file in the tree: the levels and the room of the chevron of a folder, so that the icons of one
/// level line up.
struct TreeIndent: View {
    let depth: Int

    var body: some View {
        // The row spaces its parts by 8 points; a folder has 4 between the levels, the chevron and the icon.
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
            Color.clear.frame(height: 1).iconColumn(28, icon: 14.5)
        }
        .padding(.trailing, -4)
        .accessibilityHidden(true)
    }
}

/// "Delete Completed and Cancelled Tasks…" of a note, disabled when it has none. A view of its own, so that the note
/// is read when the menu is shown and not when the row is drawn (as on the Mac).
private struct CompletedTasksButton: View {
    let session: VaultSession
    let path: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Delete Completed and Cancelled Tasks…", icon: .checkSquare)
        }
        .disabled((session.completedTaskCount(inNote: path) ?? 0) == 0)
    }
}
