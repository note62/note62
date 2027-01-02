import SharedUI
import SwiftUI
import VaultKit

/// What the lists of Notes on the iPhone share with the window.
struct NotesListsState {
    /// The chosen list, and the tag whose notes are over the tags.
    @Binding var strip: NotesStrip
    let search: VaultSearchModel
    /// Set by ⌘K: the cursor goes to the field of Search.
    @Binding var wantsSearchFocus: Bool

    var selected: Binding<NotesSection> {
        Binding(get: { strip.selected }, set: { strip.select($0) })
    }
}

/// The lists of Notes on the iPhone under the strip that chooses one of them (docs/09). A list that was shown stays in
/// the view tree, hidden, so the tree keeps its scroll position.
struct NotesLists<Tree: View>: View {
    let session: VaultSession
    let state: NotesListsState
    /// The session has opened the note or the view that was tapped.
    let showNote: () -> Void
    @ViewBuilder let tree: Tree
    @State private var visited: Set<NotesSection> = []
    @Environment(\.isPlaceShown) private var isPlaceShown
    @Environment(\.themePalette) private var palette

    private var selected: NotesSection { state.strip.selected }

    var body: some View {
        VStack(spacing: 0) {
            NotesSectionStrip(selected: state.selected)
            ZStack {
                ForEach(NotesSection.allCases, id: \.self) { section in
                    if section == selected || visited.contains(section) { shown(section) }
                }
            }
        }
        .onChange(of: selected, initial: true) { visited.insert(selected) }
        .phoneListSelection()
    }

    /// One list; hidden, it takes neither touches nor VoiceOver and does not scroll to the open note.
    private func shown(_ section: NotesSection) -> some View {
        list(of: section)
            .contentMargins(.top, section == .search ? 0 : 6, for: .scrollContent)
            .environment(\.isPlaceShown, isPlaceShown && section == selected)
            .opacity(section == selected ? 1 : 0)
            .allowsHitTesting(section == selected)
            .accessibilityHidden(section != selected)
            .zIndex(section == selected ? 1 : 0)
    }

    @ViewBuilder private func list(of section: NotesSection) -> some View {
        switch section {
        case .files: tree
        case .favorites: favorites
        case .recent: RecentNotesRows(session: session, showNote: showNote, onPage: true)
        case .tags: TagRows(session: session, openTag: { state.strip.showNotes(of: $0) }, onPage: true)
        case .views: views
        case .search:
            NotesSearchList(
                session: session, search: state.search, wantsFocus: state.$wantsSearchFocus, showNote: showNote)
        }
    }

    private var views: some View {
        List {
            SavedViewsSection(session: session, showView: showNote, onPage: true)
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.background))
        .overlay {
            if session.savedViews.isEmpty { ContentUnavailableView("No views", icon: .views) }
        }
    }

    private var favorites: some View {
        List {
            FavoritesSection(session: session, showNote: showNote, showsHeader: false)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.background))
        .overlay {
            if case .hidden = session.favoritesSectionContent {
                ContentUnavailableView(
                    "No favorites", icon: .favorite,
                    description: Text("Touch and hold a note to add it to the favorites."))
            }
        }
    }
}

/// Search in Notes: the field, and under it the results of the index with their snippets; a tap opens the note at the
/// first match.
private struct NotesSearchList: View {
    let session: VaultSession
    @Bindable var search: VaultSearchModel
    @Binding var wantsFocus: Bool
    let showNote: () -> Void
    @State private var missing = false
    @FocusState private var focused: Bool
    @Environment(\.isPlaceShown) private var isPlaceShown
    @Environment(\.isFrontPage) private var isFrontPage
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.openOwner) private var owner
    @Environment(\.themePalette) private var palette

    /// Behind the note the field gives the keyboard up.
    private var isShown: Bool { isPlaceShown && isFrontPage }

    var body: some View {
        List {
            SearchResultsList(search: search) { result in
                // The keyboard does not come back with the list.
                focused = false
                Task {
                    switch await search.open(result, in: session, owner: owner, besideList: besideNote) {
                    case .shown: showNote()
                    case .missing: missing = true
                    case .elsewhere: break
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.background))
        .overlay {
            if search.phase == .idle {
                ContentUnavailableView(
                    "Search the vault", icon: .search,
                    description: Text("Words, `tag:` and `path:` are searched in the index."))
            }
        }
        .flatSearch(text: $search.query, prompt: "Search Vault", focus: $focused, onPage: true)
        .onChange(of: isShown) { if !isShown { focused = false } }
        .onChange(of: wantsFocus && isShown, initial: true) {
            guard wantsFocus, isShown else { return }
            // After the field is on screen.
            Task {
                focused = true
                wantsFocus = false
            }
        }
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }
}

/// The strip of icons above the list of Notes. It lies on the list, so the selected icon has the colors of a selected
/// row and not those a theme gives to the right panel.
struct NotesSectionStrip: View {
    @Binding var selected: NotesSection
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(NotesSection.allCases, id: \.self) { section in
                IconStripTab(
                    symbol: section.icon, title: section.title, isSelected: section == selected,
                    color: palette.muted, active: (palette.accentText, palette.accentSoft), size: .phone
                ) { selected = section }
                .accessibilityShowsLargeContentViewer {
                    AppIconView(section.icon)
                    Text(section.title)
                }
            }
        }
        .padding(.horizontal, 12)
        .overlay(alignment: .bottom) { WindowLine(palette: palette) }
        .background(palette.underGradient(palette.background))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Lists of Notes"))
    }
}
