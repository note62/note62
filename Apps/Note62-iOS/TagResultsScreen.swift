import SharedUI
import SwiftUI

extension EnvironmentValues {
    /// Shows the notes with a tag in the search of the first column (the tablet). `nil` in the layout of the iPhone,
    /// where they are a screen pushed over the note.
    @Entry var showsTagInColumn: (@MainActor (String) -> Void)?
}

/// A tag tapped in the note this hangs on, in its editor or preview (docs/03, "Tags in the text").
struct TagOpening: ViewModifier {
    let session: VaultSession
    @Environment(\.showsTagInColumn) private var showsTagInColumn
    @State private var pushed: PushedTag?

    func body(content: Content) -> some View {
        content
            // The note on screen is the last one to appear: it takes the taps.
            .onAppear {
                session.tagOpener = showsTagInColumn ?? { pushed = PushedTag(name: $0) }
            }
            .navigationDestination(item: $pushed) { tag in
                TagResultsScreen(session: session, name: tag.name) { pushed = nil }
                    .flatBack()
            }
    }
}

private struct PushedTag: Identifiable, Hashable {
    let name: String
    var id: String { name }
}

/// The notes with a tag, pushed over the note so that Back returns to the same place of it.
private struct TagResultsScreen: View {
    let session: VaultSession
    let name: String
    /// A note was chosen: it takes the place of the one underneath.
    let done: () -> Void
    @State private var search: VaultSearchModel
    @State private var missing = false
    @Environment(\.openOwner) private var owner
    @Environment(\.themePalette) private var palette

    init(session: VaultSession, name: String, done: @escaping () -> Void) {
        self.session = session
        self.name = name
        self.done = done
        _search = State(initialValue: VaultSearchModel(session: session))
    }

    var body: some View {
        List {
            SearchResultsList(search: search) { result in
                Task {
                    // As from the search: the note opens as "Open Notes In" says, even the one underneath.
                    let opening = session.beginListOpening(besideList: false)
                    await OpenOwner.run(owner) { await search.open(result) }
                    if owner?.isActive() ?? true { session.endListOpening(opening, of: result.path) }
                    // A file is shown in Quick Look, over the results.
                    if session.opensInViewer(result.path) { return }
                    // A note deleted or renamed meanwhile does not open: the results stay.
                    if opened(result.path, in: session) {
                        done()
                    } else if owner?.isActive() ?? true {
                        missing = true
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.chrome))
        .navigationTitle(Text(verbatim: "#\(name)"))
        .navigationBarTitleDisplayMode(.inline)
        .flatBar()
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
        .onAppear { search.query = TagSearch.query(for: name) }
        // The index may still be building, and a sync changes the notes.
        .onChange(of: session.indexRevision) { search.refresh() }
        .onChange(of: session.searchRevision) { search.refresh() }
    }
}
