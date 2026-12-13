import SharedUI
import SwiftUI
import VaultKit

/// Middle column: the notes of the chosen folder.
struct NoteListColumn: View {
    let session: VaultSession
    let folder: String
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.themePalette) private var palette
    @Environment(\.openOwner) private var owner

    private var notes: [TreeItem] { session.root.item(at: folder)?.childNotes ?? [] }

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
                Button("New Note", systemImage: "square.and.pencil") {
                    Task {
                        let name = String(localized: "Untitled")
                        let created = await OpenOwner.run(owner) { await session.createNote(named: name, in: folder) }
                        if created != nil { column = .detail }
                    }
                }
            }
        }
    }

    private func row(_ note: TreeItem) -> some View {
        let selected = session.openNotePath == note.id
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
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? palette.accentText : palette.text)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(RowBackground(selected: selected))
    }
}
