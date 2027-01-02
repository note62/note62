import SharedUI
import SwiftUI
import VaultKit

/// The lists of Notes on the iPhone under the strip that chooses one of them (docs/09). A list that was shown stays in
/// the view tree, hidden, so the tree keeps its scroll position.
struct NotesLists<Tree: View>: View {
    let session: VaultSession
    @Binding var selected: NotesSection
    /// The session has opened the note that was tapped.
    let showNote: () -> Void
    @ViewBuilder let tree: Tree
    @State private var visited: Set<NotesSection> = []
    @Environment(\.isPlaceShown) private var isPlaceShown
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            NotesSectionStrip(selected: $selected)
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
            .contentMargins(.top, 6, for: .scrollContent)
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

/// The strip of icons above the list of Notes. It lies on the list, so the selected icon has the colors of a selected
/// row and not those a theme gives to the right panel.
struct NotesSectionStrip: View {
    @Binding var selected: NotesSection
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(NotesSection.allCases, id: \.self) { section in
                    IconStripTab(
                        symbol: section.icon, title: section.title, isSelected: section == selected,
                        color: palette.muted, active: (palette.accentText, palette.accentSoft)
                    ) { selected = section }
                    .accessibilityShowsLargeContentViewer {
                        AppIconView(section.icon)
                        Text(section.title)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            WindowLine(palette: palette)
        }
        .background(palette.underGradient(palette.background))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Lists of Notes"))
    }
}
