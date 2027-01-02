import SharedUI
import SwiftUI
import VaultKit

/// Search: the results of the index with their snippets; a tap opens the note at the first match.
struct PhoneSearchTab: View {
    let session: VaultSession
    let search: VaultSearchModel
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    @Binding var memory: NoteTabMemory<AppPlace>
    let newNote: NewNotePlace
    let returned: Int
    @Binding var wantsFocus: Bool
    @State private var path: [PhoneNoteRoute] = []
    @State private var missing = false
    @FocusState private var focused: Bool
    @Environment(\.openOwner) private var owner
    @Environment(\.themePalette) private var palette

    var body: some View {
        @Bindable var search = search
        NavigationStack(path: $path) {
            List {
                SearchResultsList(search: search) { result in
                    Task {
                        // Another place may be on screen when the line is found: the note is then only remembered
                        // by this one, and shown when it is chosen again.
                        let opening = session.beginListOpening(besideList: false)
                        await OpenOwner.run(owner) { await search.open(result) }
                        if owner?.isActive() ?? true { session.endListOpening(opening, of: result.path) }
                        // A file is shown in Quick Look, over the results: there is no note to push.
                        if session.opensInViewer(result.path) { return }
                        if owner?.isActive() ?? true, opened(result.path, in: session) {
                            path = [PhoneNoteRoute()]
                            memory.record(session.openNotePath, for: .search)
                        } else if !(owner?.isActive() ?? true), memory.path(for: .search) == result.path {
                            path = [PhoneNoteRoute()]
                        } else if owner?.isActive() ?? true {
                            missing = true
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .overlay {
                if search.phase == .idle {
                    ContentUnavailableView(
                        "Search the vault", icon: .search,
                        description: Text("Words, `tag:` and `path:` are searched in the index."))
                }
            }
            .navigationTitle("Search")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .flatSearch(text: $search.query, prompt: "Search Vault", focus: $focused)
            .placeMenuButton()
            .quickCapture(session: session, newNote: newNote, place: .search)
            .navigationDestination(for: PhoneNoteRoute.self) { _ in
                PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                    .flatBack()
            }
        }
        .onChange(of: returned) { path = [] }
        .onChange(of: path.isEmpty) { if path.isEmpty { memory.record(nil, for: .search) } }
        .onChange(of: isActive) {
            if isActive, memory.path(for: .search) != nil, path.isEmpty { path = [PhoneNoteRoute()] }
        }
        // ⌘K: back from a result to the field.
        .onChange(of: wantsFocus && isActive, initial: true) {
            guard wantsFocus, isActive else { return }
            memory.record(nil, for: .search)
            path = []
            // After the field is on screen again.
            Task {
                focused = true
                wantsFocus = false
            }
        }
        // The note of the place is gone: back to the results.
        .onChange(of: memory.path(for: .search)) { if memory.path(for: .search) == nil { path = [] } }
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }
}
