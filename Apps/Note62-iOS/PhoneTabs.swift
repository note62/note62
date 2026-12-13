import SharedUI
import SwiftUI
import VaultKit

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
    @Binding var tab: PhoneTab
    @State private var memory = NoteTabMemory<PhoneTab>()
    @Environment(\.themePalette) private var palette

    var body: some View {
        TabView(selection: $tab) {
            Tab("Notes", systemImage: "doc.text", value: PhoneTab.notes) {
                NotesSplitView(
                    session: session, model: model, host: host, mode: $mode, search: search, isPhone: true,
                    showsNote: tab == .notes, folder: $folder, section: $section, column: $column,
                    visibility: $visibility)
            }
            Tab("Tasks", systemImage: "checkmark.circle", value: PhoneTab.tasks) {
                PhoneTasksTab(
                    session: session, host: host, mode: $mode, isActive: tab == .tasks,
                    memory: $memory)
            }
            Tab("Search", systemImage: "magnifyingglass", value: PhoneTab.search) {
                PhoneSearchTab(
                    session: session, search: search, host: host, mode: $mode, isActive: tab == .search,
                    isCurrent: { tab == .search }, memory: $memory)
            }
            Tab("Today", systemImage: "calendar", value: PhoneTab.today) {
                PhoneTodayTab(
                    session: session, host: host, mode: $mode, isActive: tab == .today, restore: restoreNote)
            }
        }
        // Every tab gets its own note back (nothing typed is lost: the open one is written first).
        .onChange(of: tab) { _, new in
            session.openNote?.saveNow()
            restoreNote(for: new)
        }
        // A note opened from the note on screen (a link) is the one the tab shows now.
        .onChange(of: session.openNotePath) {
            memory.noteChanged(to: session.openNotePath, in: tab)
        }
        // The Notes tab shows a note while its stack is at the note.
        .onChange(of: column) {
            if tab == .notes { memory.record(column == .detail ? session.openNotePath : nil, for: .notes) }
        }
        // A solid bar in the colors of the theme.
        .toolbarBackground(palette.chrome, for: .tabBar)
        .toolbarBackgroundVisibility(.visible, for: .tabBar)
    }
}

extension PhoneTabs {
    /// Opens the note that the tab showed last; a note that is gone sends the tab back to its list.
    func restoreNote(for tab: PhoneTab) {
        let result = memory.restoration(
            whenChoosing: tab, current: session.openNotePath,
            exists: { session.root.item(at: $0)?.kind == .note })
        switch result {
        case .open(let path): session.open(path)
        case .unavailable where tab == .notes: column = .content
        // The Tasks and Search tabs see their memory empty and pop their stack.
        case .unavailable, .nothing: break
        }
    }

    /// Opens the note of the tab on screen again (a slow job of another tab has replaced it meanwhile).
    func restoreNote() { restoreNote(for: tab) }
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
    @Binding var memory: NoteTabMemory<PhoneTab>
    @State private var path: [PhoneNoteRoute] = []
    @State private var missing = false

    var body: some View {
        NavigationStack(path: $path) {
            TasksView(session: session) { row in
                session.open(row.notePath, line: row.line)
                if opened(row.notePath, in: session) {
                    // One note at a time: a second tap must not push a second editor.
                    path = [PhoneNoteRoute()]
                    memory.record(session.openNotePath, for: .tasks)
                } else {
                    missing = true
                }
            }
            .navigationDestination(for: PhoneNoteRoute.self) { _ in
                PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
            }
        }
        .onChange(of: path.isEmpty) { if path.isEmpty { memory.record(nil, for: .tasks) } }
        // The note of the tab is gone: back to the list.
        .onChange(of: memory.path(for: .tasks)) { if memory.path(for: .tasks) == nil { path = [] } }
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }
}

/// Whether the note at `path` is the open one (a path that is not a note in the vault is refused by the session).
@MainActor
func opened(_ path: String, in session: VaultSession) -> Bool {
    guard let open = session.openNotePath else { return false }
    return VaultPath.normalized(open) == VaultPath.normalized(path)
}

/// Search: the results of the index with their snippets; a tap opens the note at the first match.
struct PhoneSearchTab: View {
    let session: VaultSession
    let search: VaultSearchModel
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    /// Asked when a result is ready: whether the Search tab is still the one on screen.
    let isCurrent: @MainActor () -> Bool
    @Binding var memory: NoteTabMemory<PhoneTab>
    @State private var path: [PhoneNoteRoute] = []
    @State private var missing = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        @Bindable var search = search
        NavigationStack(path: $path) {
            List {
                SearchResultsList(search: search) { result in
                    Task {
                        // Another tab may have been chosen while the line was looked up: the result is then kept
                        // for the return to this tab, and not shown in the other one.
                        let wasOpened = await search.open(result, isWanted: isCurrent)
                        if wasOpened, opened(result.path, in: session) {
                            path = [PhoneNoteRoute()]
                            memory.record(session.openNotePath, for: .search)
                        } else if !wasOpened, session.root.item(at: result.path)?.kind == .note {
                            path = [PhoneNoteRoute()]
                            memory.record(result.path, for: .search)
                        } else {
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
                        "Search the vault", systemImage: "magnifyingglass",
                        description: Text("Words, `tag:` and `path:` are searched in the index."))
                }
            }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $search.query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search Vault")
            )
            .navigationDestination(for: PhoneNoteRoute.self) { _ in
                PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
            }
        }
        .onChange(of: path.isEmpty) { if path.isEmpty { memory.record(nil, for: .search) } }
        // The note of the tab is gone: back to the results.
        .onChange(of: memory.path(for: .search)) { if memory.path(for: .search) == nil { path = [] } }
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }
}

/// Today: the daily note, created when it is missing (the same as the command on the Mac). It is opened again every
/// time the tab is chosen, so it is today's note after midnight too.
struct PhoneTodayTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    /// Opens the note of the tab that is on screen again.
    let restore: () -> Void
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    ContentUnavailableView(
                        "No daily note", systemImage: "calendar.badge.exclamationmark",
                        description: Text("This vault has no folder for the daily notes."))
                } else {
                    PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .task(id: isActive) {
            guard isActive else { return }
            failed = false
            let path = await session.openDailyNote()
            // Another tab was chosen while the note was made: it gets its own note back.
            guard !Task.isCancelled else {
                restore()
                return
            }
            failed = path == nil
        }
    }
}
