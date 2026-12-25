import SharedUI
import SwiftUI
import VaultKit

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

    var body: some View {
        row(note)
    }

    private func row(_ note: TreeItem) -> some View {
        let selected = session.openNotePath == note.id
        let pinned = session.isPinned(note.id)
        return Button {
            open()
        } label: {
            HStack(spacing: 8) {
                if let depth { TreeIndent(depth: depth) }
                AppIconView(note.treeIcon)
                    .foregroundStyle(selected ? palette.accentText : palette.muted)
                    .iconColumn()
                Text(verbatim: note.displayName)
                    .fontWeight(selected ? .semibold : .regular)
                    .lineLimitForTextSize()
                Spacer(minLength: 0)
                if pinned {
                    AppIconView(.pinFilled, size: 14.5)
                        .foregroundStyle(palette.muted)
                        .accessibilityLabel(Text("Pinned"))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? palette.accentText : palette.text)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(RowBackground(selected: selected))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { trailingSwipe(note) }
        .swipeActions(edge: .leading) {
            // Only notes can be pinned.
            if note.kind == .note { pinButton(note, pinned: pinned) }
        }
        .contextMenu { noteMenu(note, pinned: pinned) }
        .modifier(NoteDrag(vault: session.vault.id, path: note.id))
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

    private func pinButton(_ note: TreeItem, pinned: Bool) -> some View {
        Button {
            actions.togglePin(note.id)
        } label: {
            Label(pinned ? "Unpin" : "Pin", icon: pinned ? .unpin : .pin)
        }
        .tint(palette.accent)
    }

    /// Swipe to the left: the trash, move, archive.
    @ViewBuilder private func trailingSwipe(_ note: TreeItem) -> some View {
        Button(role: .destructive) {
            actions.trash(note.id)
        } label: {
            Label("Move to Trash", icon: .trash)
        }
        .tint(palette.danger)
        Button {
            actions.move(note.id)
        } label: {
            Label("Move…", icon: .folder)
        }
        .tint(palette.accent)
        if actions.showsArchive(note.id) {
            Button {
                actions.archive(note.id)
            } label: {
                Label("Move to Archive", icon: .archive)
            }
            .tint(palette.muted)
        }
    }

    /// The actions of a note (long press).
    @ViewBuilder private func noteMenu(_ note: TreeItem, pinned: Bool) -> some View {
        if NoteWindows.isAvailable, note.opensInEditor {
            Button {
                NoteWindows.open(SceneRestoration(vaultID: session.vault.id, notePath: note.id))
            } label: {
                Label("Open in New Window", icon: .openWindow)
            }
        }
        if note.kind == .note {
            Button {
                actions.togglePin(note.id)
            } label: {
                Label(pinned ? "Unpin" : "Pin", icon: pinned ? .unpin : .pin)
            }
        }
        favoriteButton(note.id)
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
