import SharedUI
import SwiftUI
import VaultKit

/// Favorites and Recent of the iPhone (docs/09): the list of the place, and the note a tap opens over it.
struct PhoneNoteListTab: View {
    /// `.favorites` or `.recent`.
    let place: AppPlace
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    @Binding var memory: NoteTabMemory<AppPlace>
    let returned: Int
    @State private var path: [PhoneNoteRoute] = []
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack(path: $path) {
            list
                .placeMenuButton()
                .navigationDestination(for: PhoneNoteRoute.self) { _ in
                    PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                        .flatBack()
                }
        }
        .onChange(of: returned) { path = [] }
        .onChange(of: path.isEmpty) { if path.isEmpty { memory.record(nil, for: place) } }
        // The note of the place is gone: back to the list.
        .onChange(of: memory.path(for: place)) { if memory.path(for: place) == nil { path = [] } }
    }

    @ViewBuilder private var list: some View {
        if place == .recent {
            RecentNotesColumn(session: session, showNote: showNote)
        } else {
            favorites
        }
    }

    private var favorites: some View {
        List {
            FavoritesSection(session: session, showNote: showNote, showsHeader: false)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .overlay {
            if case .hidden = session.favoritesSectionContent {
                ContentUnavailableView(
                    "No favorites", icon: .favorite,
                    description: Text("Touch and hold a note to add it to the favorites."))
            }
        }
        .navigationTitle("Favorites")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasFavorites {
                FlatToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        FavoritesSortPicker()
                    } label: {
                        Label("Sort", icon: .sort)
                    }
                }
            }
        }
        .task(id: isActive) { if isActive { await session.refreshFavorites() } }
    }

    private var hasFavorites: Bool {
        if case .list = session.favoritesSectionContent { true } else { false }
    }

    /// The session has opened what was tapped: the place pushes it and remembers it.
    private func showNote() {
        if let view = session.shownViewTarget {
            memory.record(view: view, for: place)
        } else if let note = session.openNotePath {
            memory.record(note, for: place)
        } else {
            return
        }
        path = [PhoneNoteRoute()]
    }
}
