import SharedUI
import SwiftUI
import VaultKit

/// Middle column: the notes of the chosen folder.
struct NoteListColumn: View {
    let session: VaultSession
    let folder: String
    @Binding var column: NavigationSplitViewColumn
    @State private var askingFolderName = false
    @State private var folderName = ""
    @State private var folderFailure: String?
    @State private var historyPath: String?
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette
    @Environment(\.openOwner) private var owner
    @Environment(\.listsBesideNote) private var besideNote

    /// The notes of the folder, the pinned ones first.
    private var notes: [TreeItem] {
        let all = session.root.item(at: folder)?.childDocuments ?? []
        let pins = Set(session.pinnedNotes)
        return all.filter { pins.contains($0.id) } + all.filter { !pins.contains($0.id) }
    }

    var body: some View {
        List {
            ForEach(notes) { note in
                row(note)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .overlay {
            if notes.isEmpty && !session.isLoading {
                ContentUnavailableView(
                    "No notes",
                    icon: .inbox,
                    description: Text("There are no notes in this folder yet."))
            }
        }
        .noteSelecting(session, folder: folder, notes: notes)
        .navigationTitle(folder.isEmpty ? session.vault.name : VaultPath.name(of: folder))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Folder", icon: .newFolder) {
                    folderName = ""
                    askingFolderName = true
                }
            }
        }
        .noteHistory($historyPath, in: session)
        .quickCapture(
            session: session,
            newNote: NewNotePlace(folder: folder) { make in
                let created = await OpenOwner.run(owner) { await make() }
                if created != nil { column = .detail }
                return created != nil
            }
        )
        .alert("New Folder", isPresented: $askingFolderName) {
            TextField("Name", text: $folderName)
            Button("Create") { createFolder() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The folder is made in “\(folder.isEmpty ? session.vault.name : VaultPath.name(of: folder))”.")
        }
        .alert(
            "The folder could not be created",
            isPresented: Binding(get: { folderFailure != nil }, set: { if !$0 { folderFailure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(folderFailure ?? "")
        }
    }

    private func createFolder() {
        Task {
            do { try await session.makeFolder(named: folderName, in: folder) } catch {
                folderFailure = ItemText.message((error as? ItemError) ?? .other(error.localizedDescription))
            }
        }
    }

    private func row(_ note: TreeItem) -> some View {
        let selected = session.openNotePath == note.id
        let pinned = session.isPinned(note.id)
        return Button {
            session.openFromList(note.id, besideList: besideNote) { session.select(note.id) }
            column = .detail
        } label: {
            HStack(spacing: 8) {
                AppIconView(note.favoriteIcon)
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
        if NoteWindows.isAvailable {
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
                historyPath = note.id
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
