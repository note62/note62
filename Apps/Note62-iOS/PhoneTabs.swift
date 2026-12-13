import SharedUI
import SwiftUI

/// The tabs of the phone (docs/09, "iPhone").
enum PhoneTab: Hashable {
    case notes
    case tasks
    case search
    case today
}

/// A note that a tab of the phone pushes onto its own stack.
struct PhoneNoteRoute: Hashable {}

/// The tab bar of the phone: Notes (the stack folders → notes → note), Tasks, Search and Today (the daily note).
/// Every tab keeps its own navigation state while another one is shown. The vault has one open note, so the
/// editor lives only in the tab on screen.
struct PhoneTabs: View {
    let session: VaultSession
    let model: AppModel
    let host: PreviewHost
    @Binding var mode: ViewMode
    let search: VaultSearchModel
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    @Binding var visibility: NavigationSplitViewVisibility
    @State private var selection = PhoneTab.notes
    @Environment(\.themePalette) private var palette

    var body: some View {
        TabView(selection: $selection) {
            Tab("Notes", systemImage: "doc.text", value: PhoneTab.notes) {
                NotesSplitView(
                    session: session, model: model, host: host, mode: $mode, search: search, isPhone: true,
                    showsNote: selection == .notes, folder: $folder, section: $section, column: $column,
                    visibility: $visibility)
            }
            Tab("Tasks", systemImage: "checkmark.circle", value: PhoneTab.tasks) {
                PhoneTasksTab(session: session, host: host, mode: $mode, isActive: selection == .tasks)
            }
            Tab("Search", systemImage: "magnifyingglass", value: PhoneTab.search) {
                PhoneSearchTab(
                    session: session, search: search, host: host, mode: $mode, isActive: selection == .search)
            }
            Tab("Today", systemImage: "calendar", value: PhoneTab.today) {
                PhoneTodayTab(session: session, host: host, mode: $mode, isActive: selection == .today)
            }
        }
        // A solid bar in the colors of the theme.
        .toolbarBackground(palette.chrome, for: .tabBar)
        .toolbarBackgroundVisibility(.visible, for: .tabBar)
    }
}

/// The note pushed by a tab: the editor when the tab is on screen, a blank page while another tab is.
struct PhoneNoteDestination: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool

    var body: some View {
        if isActive {
            NoteColumn(session: session, host: host, mode: $mode)
        } else {
            PhoneNotePlaceholder()
        }
    }
}

/// Tasks: the views of the Mac; a tap on a task opens its note on the line of the task.
struct PhoneTasksTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    @State private var path: [PhoneNoteRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            TasksView(session: session) { row in
                session.open(row.notePath, line: row.line)
                path.append(PhoneNoteRoute())
            }
            .navigationDestination(for: PhoneNoteRoute.self) { _ in
                PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
            }
        }
    }
}

/// Search: the results of the index with their snippets; a tap opens the note at the first match.
struct PhoneSearchTab: View {
    let session: VaultSession
    let search: VaultSearchModel
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    @State private var path: [PhoneNoteRoute] = []
    @Environment(\.themePalette) private var palette

    var body: some View {
        @Bindable var search = search
        NavigationStack(path: $path) {
            List {
                SearchResultsList(search: search) { result in
                    Task {
                        await search.open(result)
                        path.append(PhoneNoteRoute())
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .overlay {
                if search.phase == .idle {
                    ContentUnavailableView(
                        "Search the vault", systemImage: "magnifyingglass",
                        description: Text("Words, `tag:` and `path:` are searched in the index."))
                }
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search Vault")
            )
            .navigationDestination(for: PhoneNoteRoute.self) { _ in
                PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
            }
        }
    }
}

/// Today: the daily note, created when it is missing (the same as the command on the Mac). It is opened again every
/// time the tab is chosen, so it is today's note after midnight too.
struct PhoneTodayTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    ContentUnavailableView(
                        "No daily note", systemImage: "calendar.badge.exclamationmark",
                        description: Text("Today's note cannot be opened or created in this vault."))
                } else {
                    PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .task(id: isActive) {
            guard isActive else { return }
            failed = await session.openDailyNote() == nil
        }
    }
}
