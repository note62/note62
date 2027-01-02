import EditorKit
import SharedUI
import SwiftUI
import VaultKit

/// The Notes tab of the phone: the list chosen in the strip and the note, as a stack in a narrow window and beside each
/// other in a wide one.
struct NotesSplitView: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    /// Whether the note column shows the editor: only one tab at a time does, because there is one open note.
    let showsNote: Bool
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    @Binding var visibility: NavigationSplitViewVisibility
    let lists: NotesListsState
    /// Of the window: inside a column of the split view the size class is that of the column.
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            if sizeClass == .compact { stack } else { columns }
        }
        .environment(\.listsBesideNote, sizeClass == .regular)
        // Rename, move, delete and pin of the notes and folders of the tree.
        .itemManagement(session)
    }

    /// What lies over the lists.
    private enum Route: Hashable {
        case tag(String)
        case note
    }

    private var tagRoute: [Route] { lists.strip.tag.map { [.tag($0)] } ?? [] }

    /// The lists, the notes of a tag over the tags, and the note over both.
    private var stack: some View {
        let path = Binding(
            get: { tagRoute + (column == .detail ? [.note] : []) },
            set: { routes in
                if column == .detail, !routes.contains(.note) { column = .sidebar }
                closeTag(unlessIn: routes)
            })
        return NavigationStack(path: path) { screen.navigationDestination(for: Route.self) { pushed($0).flatBack() } }
    }

    /// A wide window (a large phone in landscape): the list beside the note.
    private var columns: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            NavigationStack(path: Binding(get: { tagRoute }, set: closeTag)) {
                screen.navigationDestination(for: Route.self) { pushed($0).flatBack() }
            }
            // Six icons of the strip, 44 pt each, fit the narrowest column.
            .navigationSplitViewColumnWidth(min: 288, ideal: 288, max: 320)
        } detail: {
            noteColumn
        }
    }

    private func closeTag(unlessIn routes: [Route]) {
        if lists.strip.tag != nil, Set(routes).isDisjoint(with: tagRoute) { lists.strip.select(.tags) }
    }

    @ViewBuilder private func pushed(_ route: Route) -> some View {
        switch route {
        case .tag(let name): screen(tag: name)
        case .note: noteColumn
        }
    }

    private var screen: some View { screen(tag: nil) }

    private func screen(tag: String?) -> some View {
        PhoneNotesTreeScreen(
            session: session, folder: $folder, section: $section, column: $column, lists: lists, tag: tag
        )
        .phoneFoldersBackground()
    }

    @ViewBuilder private var noteColumn: some View {
        if showsNote {
            NoteOrView(session: session, host: host, mode: $mode)
        } else {
            PhoneNotePlaceholder()
        }
    }
}
