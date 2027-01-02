import EditorKit
import SharedUI
import SwiftUI
import VaultKit

/// Notes of the phone with Today and Home: the list chosen in the strip and the note. In a narrow window they are two
/// screens that a finger changes, in a wide one Notes has them beside each other and Today and Home are the note alone.
struct NotesSplitView: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    /// The place on screen. The note column shows the editor only in one place at a time, because there is one open note.
    let place: AppPlace
    let pages: PhonePagesModel
    /// Today has no folder for its note.
    let hasNoDailyNote: Bool
    /// The owner of the jobs that the note on screen starts.
    let noteOwner: OpenOwner
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    @Binding var visibility: NavigationSplitViewVisibility
    let lists: NotesListsState
    /// Of the window: inside a column of the split view the size class is that of the column.
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            if sizeClass == .compact { screens } else { wide }
        }
        .environment(\.listsBesideNote, sizeClass == .regular)
        // Rename, move, delete and pin of the notes and folders of the tree.
        .itemManagement(session)
    }

    /// What lies over the lists.
    private enum Route: Hashable { case tag(String) }

    private var tagRoute: [Route] { lists.strip.tag.map { [.tag($0)] } ?? [] }

    /// The lists with the notes of a tag pushed over the tags, and the note to the right of them.
    private var screens: some View {
        PhonePagesView(model: pages, pop: pop) {
            listStack
        } content: {
            noteStack(back: { pages.move(to: .list) })
        } panel: {
            EmptyView()
        }
        .onChange(of: lists.strip.tag, initial: true) { pages.pushed[.list] = lists.strip.tag == nil ? 0 : 1 }
    }

    private func pop(_ page: PhonePage) {
        if page == .list { lists.strip.select(.tags) }
    }

    private var listStack: some View {
        // A closure, not `set: closeTag`: the compiler of Xcode 26.6 (Swift 6.3.3) crashes on the method itself.
        NavigationStack(path: Binding(get: { tagRoute }, set: { closeTag(unlessIn: $0) })) {
            screen.navigationDestination(for: Route.self) { pushed($0).flatBack() }
        }
    }

    /// The note of the place as a screen of its own.
    private func noteStack(back: (() -> Void)?) -> some View {
        NavigationStack {
            Group {
                if place == .today, hasNoDailyNote {
                    ContentUnavailableView(
                        "No daily note", icon: .calendarProblem,
                        description: Text("This vault has no folder for the daily notes.")
                    )
                    .flatBar()
                } else {
                    noteColumn(isShown: place.screen == .notes)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .flatBack(action: back)
        }
        .environment(\.placeName, placeName)
        .environment(\.openOwner, noteOwner)
    }

    private var placeName: String? {
        switch place {
        case .today where session.isTodaysNoteShown: String(localized: "Today")
        case .home where session.isHomeNoteShown: String(localized: "Home")
        default: nil
        }
    }

    /// A wide window (a large phone in landscape).
    private var wide: some View {
        ZStack {
            columns
                .opacity(showsNoteAlone ? 0 : 1)
                .allowsHitTesting(!showsNoteAlone)
                .accessibilityHidden(showsNoteAlone)
            if showsNoteAlone { noteStack(back: nil) }
        }
    }

    private var showsNoteAlone: Bool { place == .today || place == .home }

    private var columns: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            listStack
                // Six icons of the strip, 44 pt each, fit the narrowest column.
                .navigationSplitViewColumnWidth(min: 288, ideal: 288, max: 320)
        } detail: {
            noteColumn(isShown: place == .notes)
        }
    }

    private func closeTag(unlessIn routes: [Route]) {
        if lists.strip.tag != nil, Set(routes).isDisjoint(with: tagRoute) { lists.strip.select(.tags) }
    }

    @ViewBuilder private func pushed(_ route: Route) -> some View {
        switch route {
        case .tag(let name): screen(tag: name)
        }
    }

    private var screen: some View { screen(tag: nil) }

    private func screen(tag: String?) -> some View {
        PhoneNotesTreeScreen(
            session: session, folder: $folder, section: $section, column: $column, lists: lists, tag: tag
        )
        .phoneFoldersBackground()
    }

    @ViewBuilder private func noteColumn(isShown: Bool) -> some View {
        if isShown {
            NoteOrView(session: session, host: host, mode: $mode)
        } else {
            PhoneNotePlaceholder()
        }
    }
}
