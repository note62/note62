import EditorKit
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

extension EnvironmentValues {
    /// The tab of the phone whose jobs open notes (nil on the tablet).
    @Entry var openOwner: OpenOwner?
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
    @Binding var handoff: String?
    @State private var memory = NoteTabMemory<PhoneTab>()
    @Environment(\.themePalette) private var palette

    var body: some View {
        TabView(selection: $tab) {
            Tab("Notes", icon: .note, value: PhoneTab.notes) {
                NotesSplitView(
                    session: session, model: model, host: host, mode: $mode, search: search, isPhone: true,
                    showsNote: tab == .notes, folder: $folder, section: $section, column: $column,
                    visibility: $visibility, openTag: showTag
                )
                .environment(\.openOwner, owner(for: .notes))
            }
            Tab("Tasks", icon: .tasks, value: PhoneTab.tasks) {
                PhoneTasksTab(
                    session: session, host: host, mode: $mode, isActive: tab == .tasks,
                    memory: $memory, newNote: newNotePlace
                )
                .environment(\.openOwner, owner(for: .tasks))
            }
            Tab("Search", icon: .search, value: PhoneTab.search) {
                PhoneSearchTab(
                    session: session, search: search, host: host, mode: $mode, isActive: tab == .search,
                    memory: $memory, newNote: newNotePlace
                )
                .environment(\.openOwner, owner(for: .search))
            }
            Tab("Today", icon: .calendar, value: PhoneTab.today) {
                PhoneTodayTab(
                    session: session, host: host, mode: $mode, isActive: tab == .today, newNote: newNotePlace
                )
                .environment(\.openOwner, owner(for: .today))
            }
        }
        // Every tab gets its own note back (nothing typed is lost: the open one is written first).
        .onChange(of: tab) { _, new in
            session.openNote?.saveNow()
            // A note opened from outside while another tab was shown belongs to the Notes tab now.
            if new == .notes, let path = handoff { memory.park(path, line: nil, for: .notes) }
            handoff = nil
            restoreNote(for: new)
            // A note made in the Notes tab while another one was on screen is waiting in its stack.
            if new == .notes, memory.path(for: .notes) != nil { column = .detail }
        }
        // A note opened from the note on screen (a link) is the one the tab shows now.
        // A note that was renamed, moved or deleted: the tabs follow it, or forget it.
        .onChange(of: session.pathChange.revision) { memory.apply(session.pathChange) }
        .onChange(of: session.openNotePath) {
            memory.noteChanged(to: session.openNotePath, in: tab)
        }
        // A view shown in the Notes tab is what the tab comes back to.
        // The target changes too when a saved view is renamed or deleted under the same model.
        .onChange(of: session.shownViewTarget) {
            if tab == .notes, column == .detail, let view = session.shownViewTarget {
                memory.record(view: view, for: .notes)
            }
        }
        // The Notes tab shows a note while its stack is at the note.
        .onChange(of: column) {
            guard tab == .notes else { return }
            if column == .detail, let view = session.shownViewTarget {
                memory.record(view: view, for: .notes)
            } else {
                memory.record(column == .detail ? session.openNotePath : nil, for: .notes)
            }
        }
        // A solid bar in the colors of the theme.
        .toolbarBackground(palette.chrome, for: .tabBar)
        .toolbarBackgroundVisibility(.visible, for: .tabBar)
    }
}

extension PhoneTabs {
    /// The notes with a tag, in the Search tab, which shows the results and not the note it showed last.
    func showTag(_ name: String) {
        search.query = TagSearch.query(for: name)
        memory.record(nil, for: .search)
        tab = .search
    }

    /// The owner of the jobs of a tab that open notes: a note that is ready when the tab is not on screen any more
    /// is only remembered by the tab.
    func owner(for target: PhoneTab) -> OpenOwner {
        OpenOwner(
            isActive: { tab == target },
            park: { path, line in
                memory.park(path, line: line, for: target)
            })
    }

    /// A new note from the "+" of a tab other than Notes: made in the folder of the Notes tab, which then shows it
    /// (the note is parked for that tab until it is chosen).
    var newNotePlace: NewNotePlace {
        NewNotePlace(folder: folder) { make in
            let created = await OpenOwner.run(owner(for: .notes)) { await make() }
            if created != nil { tab = .notes }
            return created != nil
        }
    }

    /// Opens the note that the tab showed last; a note that is gone sends the tab back to its list.
    func restoreNote(for tab: PhoneTab) {
        let result = memory.restoration(
            whenChoosing: tab, current: session.openNotePath,
            exists: { session.root.item(at: $0)?.opensInEditor == true })
        switch result {
        case .open(let path, let line): session.open(path, line: line)
        // Only the Notes tab remembers a view.
        case .view(let view):
            if !session.showAgain(view) { column = .content }
        case .unavailable where tab == .notes: column = .content
        // The Tasks and Search tabs see their memory empty and pop their stack.
        case .unavailable, .nothing: break
        }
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
            NoteOrView(session: session, host: host, mode: $mode)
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
    let newNote: NewNotePlace
    @State private var path: [PhoneTasksRoute] = []
    /// The board and the calendar of tasks, kept so that they come back as they were left.
    @State private var views: [NewViewKind: ViewPanelModel] = [:]
    @State private var missing = false

    var body: some View {
        NavigationStack(path: $path) {
            TasksView(
                session: session,
                open: { row in openNote(row.notePath, line: row.line, under: []) },
                show: { kind in
                    views[kind] = views[kind] ?? session.detachedViewModel(kind)
                    path = [.view(kind)]
                }
            )
            .quickCapture(session: session, newNote: newNote)
            .navigationDestination(for: PhoneTasksRoute.self) { route in
                switch route {
                case .view(let kind):
                    if let model = views[kind] {
                        DetachedViewScreen(session: session, model: model) { notePath, line in
                            openNote(notePath, line: line, under: [.view(kind)])
                        }
                    }
                case .note:
                    PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                }
            }
        }
        .onChange(of: path.last) { if path.last != .note { memory.record(nil, for: .tasks) } }
        .onChange(of: isActive) {
            if isActive, memory.path(for: .tasks) != nil, path.last != .note { path.append(.note) }
        }
        // The note of the tab is gone: back to where it was opened from.
        .onChange(of: memory.path(for: .tasks)) {
            if memory.path(for: .tasks) == nil, path.last == .note { path.removeLast() }
        }
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }

    /// Pushes the note on top of `below`; one note at a time, so a second tap does not push a second editor.
    private func openNote(_ notePath: String, line: Int?, under below: [PhoneTasksRoute]) {
        session.openFromList(notePath, besideList: false) {
            session.open(notePath, line: line.map { .disk(DiskLine($0)) })
        }
        if opened(notePath, in: session) {
            path = below + [.note]
            memory.record(session.openNotePath, for: .tasks)
        } else {
            missing = true
        }
    }
}

/// What the tasks tab of the phone pushes.
enum PhoneTasksRoute: Hashable {
    case view(NewViewKind)
    case note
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
    @Binding var memory: NoteTabMemory<PhoneTab>
    let newNote: NewNotePlace
    @State private var path: [PhoneNoteRoute] = []
    @State private var missing = false
    @Environment(\.openOwner) private var owner
    @Environment(\.themePalette) private var palette

    var body: some View {
        @Bindable var search = search
        NavigationStack(path: $path) {
            List {
                SearchResultsList(search: search) { result in
                    Task {
                        // Another tab may be on screen when the line is found: the note is then only remembered
                        // by this tab, and shown when it is chosen again.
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
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $search.query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search Vault")
            )
            .quickCapture(session: session, newNote: newNote)
            .navigationDestination(for: PhoneNoteRoute.self) { _ in
                PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
            }
        }
        .onChange(of: path.isEmpty) { if path.isEmpty { memory.record(nil, for: .search) } }
        .onChange(of: isActive) {
            if isActive, memory.path(for: .search) != nil, path.isEmpty { path = [PhoneNoteRoute()] }
        }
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
    let newNote: NewNotePlace
    @State private var failed = false
    @Environment(\.openOwner) private var owner

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    ContentUnavailableView(
                        "No daily note", icon: .calendarProblem,
                        description: Text("This vault has no folder for the daily notes."))
                } else {
                    PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .quickCapture(session: session, newNote: newNote)
        }
        .task(id: isActive) {
            guard isActive else { return }
            failed = false
            let path = await OpenOwner.run(owner) { await session.openDailyNote() }
            guard !Task.isCancelled else { return }
            failed = path == nil
        }
    }
}
