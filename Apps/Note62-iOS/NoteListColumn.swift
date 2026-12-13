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
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette
    @Environment(\.openOwner) private var owner

    /// The notes of the folder, the pinned ones first.
    private var notes: [TreeItem] {
        let all = session.root.item(at: folder)?.childNotes ?? []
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
                    systemImage: "tray",
                    description: Text("There are no notes in this folder yet."))
            }
        }
        .navigationTitle(folder.isEmpty ? session.vault.name : VaultPath.name(of: folder))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Folder", systemImage: "folder.badge.plus") {
                    folderName = ""
                    askingFolderName = true
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Note", systemImage: "square.and.pencil") {
                    Task {
                        let name = String(localized: "Untitled")
                        let created = await OpenOwner.run(owner) { await session.createNote(named: name, in: folder) }
                        if created != nil { column = .detail }
                    }
                }
            }
        }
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
            session.select(note.id)
            column = .detail
        } label: {
            HStack(spacing: 8) {
                Image(systemName: note.isLocked ? "lock.fill" : "doc.text")
                    .foregroundStyle(selected ? palette.accentText : palette.muted)
                    .frame(width: 22)
                Text(verbatim: note.displayName)
                    .fontWeight(selected ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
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
            Button {
                actions.togglePin(note.id)
            } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
            }
            .tint(palette.accent)
        }
        .contextMenu { noteMenu(note, pinned: pinned) }
    }

    /// Swipe to the left: the trash, move, archive.
    @ViewBuilder private func trailingSwipe(_ note: TreeItem) -> some View {
        Button(role: .destructive) {
            actions.trash(note.id)
        } label: {
            Label("Move to Trash", systemImage: "trash")
        }
        .tint(palette.danger)
        Button {
            actions.move(note.id)
        } label: {
            Label("Move…", systemImage: "folder")
        }
        .tint(palette.accent)
        if actions.showsArchive(note.id) {
            Button {
                actions.archive(note.id)
            } label: {
                Label("Move to Archive", systemImage: "archivebox")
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
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }
        }
        Button {
            actions.togglePin(note.id)
        } label: {
            Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
        }
        Button {
            actions.rename(note.id)
        } label: {
            Label("Rename…", systemImage: "pencil")
        }
        Button {
            actions.move(note.id)
        } label: {
            Label("Move…", systemImage: "folder")
        }
        if actions.showsArchive(note.id) {
            Button {
                actions.archive(note.id)
            } label: {
                Label("Move to Archive", systemImage: "archivebox")
            }
        }
        Divider()
        protectionButton(note)
        Divider()
        Button(role: .destructive) {
            actions.trash(note.id)
        } label: {
            Label("Move to Trash", systemImage: "trash")
        }
    }

    /// Protect a note with a password, or remove the protection (which needs the notes unlocked, as on the Mac).
    @ViewBuilder private func protectionButton(_ note: TreeItem) -> some View {
        if note.isLocked {
            Button {
                actions.lock(.unlockForGood(path: note.id, isFolder: false))
            } label: {
                Label("Remove Password Protection…", systemImage: "lock.open")
            }
            .disabled(session.locks.state != .unlocked)
        } else {
            Button {
                actions.lock(.lock(path: note.id, isFolder: false))
            } label: {
                Label("Protect with Password…", systemImage: "lock")
            }
        }
    }
}
