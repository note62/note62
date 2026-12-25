import SharedUI
import SwiftUI
import VaultKit

/// Middle column: the notes of the chosen folder.
struct NoteListColumn: View {
    let session: VaultSession
    let folder: String
    @Binding var column: NavigationSplitViewColumn
    @State private var askingFolderName = false
    @State private var historyPath: String?
    @Environment(\.themePalette) private var palette
    @Environment(\.openOwner) private var owner

    /// The notes of the folder, the pinned ones first.
    private var notes: [TreeItem] {
        session.root.item(at: folder)?.listedDocuments(
            order: session.sortOrder, pinned: session.pinnedNotes) ?? []
    }

    private var newNotePlace: NewNotePlace {
        NewNotePlace(folder: folder) { make in
            let created = await OpenOwner.run(owner) { await make() }
            if created != nil { column = .detail }
            return created != nil
        }
    }

    var body: some View {
        List {
            ForEach(notes) { note in
                NoteRow(
                    session: session, note: note, showNote: { column = .detail },
                    showHistory: { historyPath = $0 })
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
                Button("New Folder", icon: .newFolder) { askingFolderName = true }
            }
        }
        .noteHistory($historyPath, in: session)
        .quickCapture(session: session, newNote: newNotePlace)
        .newFolderPrompt(in: folder, of: session, asking: $askingFolderName)
    }
}
