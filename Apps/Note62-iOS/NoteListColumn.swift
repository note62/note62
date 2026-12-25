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
    private let isPhone = UIDevice.current.userInterfaceIdiom == .phone

    /// The notes of the folder, the pinned ones first.
    private var notes: [TreeItem] {
        session.root.item(at: folder)?.listedDocuments(
            order: session.sortOrder, pinned: session.pinnedNotes, editedOnly: true) ?? []
    }

    private var newNotePlace: NewNotePlace {
        var place = NewNotePlace(folder: folder) { make in
            let created = await OpenOwner.run(owner) { await make() }
            if created != nil { column = .detail }
            return created != nil
        }
        if isPhone { place.newFolder = { askingFolderName = true } }
        return place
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
        // The phone has New Folder in the long press of New Note.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isPhone {
                    TreeSortMenu()
                } else {
                    Button("New Folder", icon: .newFolder) { askingFolderName = true }
                }
            }
        }
        .noteHistory($historyPath, in: session)
        .quickCapture(
            session: session, newNote: newNotePlace,
            button: isPhone && AppPlace.notes.capture == .newNote ? .newNote : .all
        )
        .newFolderPrompt(in: folder, of: session, asking: $askingFolderName)
    }
}
