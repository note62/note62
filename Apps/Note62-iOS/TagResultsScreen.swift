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
    @Environment(\.themePalette) private var palette

    var body: some View {
        TagResultsList(session: session, name: name, showNote: done)
            .background(palette.underGradient(palette.chrome))
            .navigationTitle(Text(verbatim: "#\(name)"))
            .navigationBarTitleDisplayMode(.inline)
            .flatBar()
    }
}

/// The notes with a tag in the place of the tags in Notes of the iPhone, under the same strip.
struct NotesOfTagScreen: View {
    let session: VaultSession
    let name: String
    let selected: Binding<NotesSection>
    let showNote: () -> Void
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            NotesSectionStrip(selected: selected)
            TagResultsList(session: session, name: name, besideList: besideNote, showNote: showNote)
                .background(palette.underGradient(palette.background))
        }
        .phoneListSelection()
        .navigationTitle(Text(verbatim: "#\(name)"))
        .navigationBarTitleDisplayMode(.inline)
        .flatBar()
    }
}

/// The rows of the notes with a tag. They have a search of their own, so the query of Search stays as it is.
private struct TagResultsList: View {
    let session: VaultSession
    let name: String
    /// As from the search: the note opens as "Open Notes In" says, even the one underneath.
    let besideList: Bool
    /// The session has opened the note that was tapped.
    let showNote: () -> Void
    @State private var search: VaultSearchModel
    @State private var missing = false
    @Environment(\.openOwner) private var owner

    init(session: VaultSession, name: String, besideList: Bool = false, showNote: @escaping () -> Void) {
        self.session = session
        self.name = name
        self.besideList = besideList
        self.showNote = showNote
        _search = State(initialValue: VaultSearchModel(session: session))
    }

    var body: some View {
        List {
            SearchResultsList(search: search) { result in
                Task {
                    switch await search.open(result, in: session, owner: owner, besideList: besideList) {
                    case .shown: showNote()
                    case .missing: missing = true
                    case .elsewhere: break
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
        .onAppear { search.query = TagSearch.query(for: name) }
        // The index may still be building, and a sync changes the notes.
        .onChange(of: session.indexRevision) { search.refresh() }
        .onChange(of: session.searchRevision) { search.refresh() }
    }
}
