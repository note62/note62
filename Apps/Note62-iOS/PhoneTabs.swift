import EditorKit
import SharedUI
import SwiftUI
import VaultKit

extension EnvironmentValues {
    /// The place of the phone whose jobs open notes (nil on the tablet).
    @Entry var openOwner: OpenOwner?
    /// False for a place of the phone that is kept while another one is on screen.
    @Entry var isPlaceShown = true
    /// The name of the place, for a first screen that is a note.
    @Entry var placeName: String?
}

/// A note that a place of the phone pushes onto its own stack.
struct PhoneNoteRoute: Hashable {}

/// The places of the phone with the bar of the app at the bottom (docs/09). Every place keeps its own navigation state
/// while another one is shown, so the places that were visited stay in the view tree, hidden (the tab view of the
/// system moves a sixth tab behind "More"). The vault has one open note, so the editor lives only in the place on screen.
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
    @Binding var tab: AppPlace
    @Binding var handoff: String?
    /// Set by ⌘K: the Search place shows its field with the cursor in it.
    @Binding var wantsSearchFocus: Bool
    @State private var memory = NoteTabMemory<AppPlace>()
    @State private var visits = PlaceVisits()
    @AppStorage(PhoneBarChoice.storageKey) private var barChoice = ""
    /// How often the person chose Today: only then its note opens to be written in, not when the place comes back
    /// after a restart.
    @State private var todayChosen = 0
    @State private var keyboardShown = false
    @State private var menuShown = false
    @State private var noteScreens = PhoneNoteScreens()
    @State private var network = PhoneNetwork()
    @State private var bottomInset: CGFloat = 0
    @State private var menuSheet: MenuSheet?
    /// What a sheet of the menu asked for, done once it is gone.
    @State private var afterSheet: (() -> Void)?
    @State private var trashBrowser: TrashModel?
    @State private var lockFlow: LockFlow?
    @Environment(NotesDialogsModel.self) private var dialogs
    @Environment(SidePanelModel.self) private var panel
    @Environment(WindowSheets.self) private var sheets

    private enum MenuSheet: String, Identifiable {
        case vaults, views
        var id: String { rawValue }
    }

    private var places: [AppPlace] {
        PhoneBarChoice(stored: barChoice)
            .bar(hasHomePage: session.homeButtonPath != nil, dailyNotes: session.dailyNotesEnabled)
    }

    private var menuButton: PlaceMenuButton {
        let state = session.sync.map {
            MenuSyncState(indicator: $0.indicator, needsDecision: $0.firstSyncQuestion != nil)
        }
        return PlaceMenuButton(needsAttention: state?.needsAttention == true) {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            model.refreshRecents()
            withAnimation { menuShown = true }
        }
    }

    /// The bar is on screen: not under the keyboard, and the selection of notes has a bar of its own at the bottom.
    private var showsBar: Bool { !keyboardShown && !dialogs.isSelecting }

    private var showsStatus: Bool { showsBar && PhoneStatusLine.fits(bottomInset: bottomInset) }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    ForEach(AppPlace.allCases, id: \.self) { place in
                        if place == tab || visits.visited.contains(place) { shown(place) }
                    }
                }
                if showsBar {
                    PlaceBar(places: places, active: tab, choose: choose)
                        // Below the bar, in the space of the home indicator: the bar keeps its height.
                        .overlay(alignment: .bottom) {
                            if showsStatus {
                                PlaceStatusLine(
                                    session: session, showsNote: noteScreens.showsNote(in: tab), place: tab,
                                    network: network
                                )
                                .offset(y: PlaceStatusLine.height)
                            }
                        }
                }
            }
            .accessibilityHidden(menuShown)
            if menuShown {
                PlaceMenuPanel(
                    session: session, model: model, close: { withAnimation { menuShown = false } }, choose: perform)
            }
        }
        .environment(\.placeMenu, menuButton)
        .environment(noteScreens)
        .environment(\.showsBarStatus, showsStatus)
        .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.bottom) { bottomInset = $0 }
        .task { await network.watch() }
        .onAppear {
            visits.visit(tab)
            guard tab == .notes, column == .detail else { return }
            if let view = session.shownViewTarget {
                memory.record(view: view, for: .notes)
            } else {
                memory.record(session.openNotePath, for: .notes)
            }
        }
        // A list on screen shows no journal, although the note stays in the editor (docs/16).
        .onChange(of: noteScreens.showsNote(in: tab), initial: true) { _, shown in session.noteIsOnScreen = shown }
        .onDisappear { session.noteIsOnScreen = true }
        .modifier(KeyboardPresence(isShown: $keyboardShown))
        .sheet(item: $menuSheet, onDismiss: runAfterSheet, content: menuContent)
        .sheet(item: $trashBrowser) { model in
            TrashSheet(model: model) { trashBrowser = nil }
        }
        .sheet(item: $lockFlow) { flow in
            LockFlowSheet(session: session, flow: flow) { lockFlow = nil }
        }
        // A home page or the daily notes turned off take their place with them.
        .onChange(of: [session.homeButtonPath != nil, session.dailyNotesEnabled]) {
            tab = tab.available(hasHomePage: session.homeButtonPath != nil, dailyNotes: session.dailyNotesEnabled)
        }
        // Every place gets its own note back (nothing typed is lost: the open one is written first).
        .onChange(of: tab) { _, new in
            visits.visit(new)
            session.openNote?.saveNow()
            // A note opened from outside while another place was shown belongs to Notes now.
            if new == .notes, let path = handoff { memory.park(path, line: nil, for: .notes) }
            handoff = nil
            restoreNote(for: new)
            // A note made in Notes while another place was on screen is waiting in its stack.
            if new == .notes, memory.path(for: .notes) != nil { column = .detail }
            if new == .notes { session.expandFolderOfMarkedNote() }
        }
        // A note that was renamed, moved or deleted: the places follow it, or forget it.
        .onChange(of: session.pathChange.revision) { memory.apply(session.pathChange) }
        // A note opened from the note on screen (a link) is the one the place shows now.
        .onChange(of: session.openNotePath) {
            memory.noteChanged(to: session.openNotePath, in: tab)
        }
        // A view shown in Notes is what the place comes back to.
        // The target changes too when a saved view is renamed or deleted under the same model.
        .onChange(of: session.shownViewTarget) {
            if tab == .notes, column == .detail, let view = session.shownViewTarget {
                memory.record(view: view, for: .notes)
            }
        }
        // Notes shows a note while its stack is at the note.
        .onChange(of: column) {
            guard tab == .notes else { return }
            if column == .detail, let view = session.shownViewTarget {
                memory.record(view: view, for: .notes)
            } else {
                memory.record(column == .detail ? session.openNotePath : nil, for: .notes)
            }
        }
    }

    /// One place; hidden, it takes neither touches nor VoiceOver.
    private func shown(_ place: AppPlace) -> some View {
        content(of: place)
            .environment(\.openOwner, owner(for: place))
            .environment(\.phonePlace, place)
            .environment(\.isPlaceShown, tab == place)
            .opacity(tab == place ? 1 : 0)
            .allowsHitTesting(tab == place)
            .accessibilityHidden(tab != place)
            .zIndex(tab == place ? 1 : 0)
    }

    @ViewBuilder private func content(of place: AppPlace) -> some View {
        let returned = visits.returns[place, default: 0]
        switch place {
        case .notes:
            NotesSplitView(
                session: session, host: host, mode: $mode, showsNote: tab == .notes, folder: $folder,
                section: $section, column: $column, visibility: $visibility)
        case .tasks:
            PhoneTasksTab(
                session: session, host: host, mode: $mode, isActive: tab == .tasks, memory: $memory,
                newNote: newNotePlace, returned: returned)
        case .journals:
            PhoneJournalsTab(
                session: session, host: host, mode: $mode, isActive: tab == .journals, memory: $memory,
                returned: returned)
        case .search:
            PhoneSearchTab(
                session: session, search: search, host: host, mode: $mode, isActive: tab == .search,
                memory: $memory, newNote: newNotePlace, returned: returned, wantsFocus: $wantsSearchFocus)
        case .favorites, .recent:
            PhoneNoteListTab(
                place: place, session: session, host: host, mode: $mode, isActive: tab == place, memory: $memory,
                returned: returned)
        case .tags:
            NavigationStack {
                TagsColumn(session: session, openTag: showTag).placeMenuButton()
                    .quickCapture(session: session, newNote: newNotePlace, place: .tags)
            }
        case .today:
            PhoneTodayTab(
                session: session, host: host, mode: $mode, isActive: tab == .today, newNote: newNotePlace,
                returned: returned, chosen: todayChosen)
        case .home:
            PhoneHomeTab(
                session: session, host: host, mode: $mode, isActive: tab == .home, newNote: newNotePlace,
                returned: returned)
        }
    }

    private func choose(_ place: AppPlace) {
        if place == .today { todayChosen += 1 }
        guard visits.choose(place, active: tab) else {
            tab = place
            return
        }
        if place == .notes {
            section = .notes
            column = .sidebar
        }
    }
}

extension PhoneTabs {
    /// The notes with a tag, in Search, which shows the results and not the note it showed last.
    func showTag(_ name: String) {
        search.query = TagSearch.query(for: name)
        memory.record(nil, for: .search)
        tab = .search
    }

    /// The owner of the jobs of a place that open notes: a note that is ready when the place is not on screen any more
    /// is only remembered by the place.
    func owner(for target: AppPlace) -> OpenOwner {
        OpenOwner(
            isActive: { tab == target },
            park: { path, line in
                memory.park(path, line: line, for: target)
            })
    }

    /// A new note from a place other than Notes: made in the folder of Notes, which then shows it (the note is parked
    /// for that place until it is chosen).
    var newNotePlace: NewNotePlace {
        NewNotePlace(folder: folder) { make in
            let created = await OpenOwner.run(owner(for: .notes)) { await make() }
            if created != nil { tab = .notes }
            return created != nil
        }
    }

    /// Opens the note that the place showed last; a note that is gone sends it back to its list.
    func restoreNote(for tab: AppPlace) {
        let result = memory.restoration(
            whenChoosing: tab, current: session.openNotePath,
            exists: { session.root.item(at: $0)?.opensInEditor == true })
        switch result {
        case .open(let path, let line): session.open(path, line: line)
        // Only Notes remembers a view.
        case .view(let view):
            if !session.showAgain(view), tab == .notes { column = .content }
        case .unavailable where tab == .notes: column = .content
        // The other places see their memory empty and pop their stack.
        case .unavailable, .nothing: break
        }
    }

    /// What was opened from a sheet of the menu (a view) is shown in Notes.
    private func showInNotes() {
        if let view = session.shownViewTarget {
            memory.record(view: view, for: .notes)
        } else if let path = session.openNotePath {
            if tab != .notes { handoff = path }
            folder = VaultPath.parent(of: path)
            section = .notes
        }
        tab = .notes
        column = .detail
    }

    private func perform(_ choice: PlaceMenuChoice) {
        switch choice {
        case .openVault(let open): Task { await open() }
        case .manageVaults: menuSheet = .vaults
        case .place(let place): choose(place)
        case .views: menuSheet = .views
        case .agent: panel.toggle(.agent)
        case .sync: sheets.shown = .sync
        case .trash: trashBrowser = session.makeTrashModel()
        case .lockNotes: session.lockNotes()
        case .unlockNotes: lockFlow = .unlockAll
        case .settings: sheets.shown = .settings(start: nil)
        }
    }

    @ViewBuilder private func menuContent(_ sheet: MenuSheet) -> some View {
        switch sheet {
        case .vaults:
            ManageVaultsSheet(session: session, model: model) { afterSheet = $0 }
        case .views:
            SavedViewsSheet(session: session, showView: showInNotes)
        }
    }

    private func runAfterSheet() {
        let action = afterSheet
        afterSheet = nil
        action?()
    }
}

/// The note pushed by a place: the editor when the place is on screen, a blank page while another one is.
struct PhoneNoteDestination: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    /// Why the undo of a rename from the title menu could not be done.
    @State private var failure: String?

    var body: some View {
        if isActive {
            NoteOrView(session: session, host: host, mode: $mode)
                // Outside the Notes tab there is no `ItemManagement`: the way back from a rename is offered here.
                .overlay(alignment: .bottom) { RefactorUndoBar(session: session) { failure = $0 } }
                .alert(
                    "The change could not be made",
                    isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(failure ?? "")
                }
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
    @Binding var memory: NoteTabMemory<AppPlace>
    let newNote: NewNotePlace
    let returned: Int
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
                },
                openHabit: { path = [.habit($0.path)] },
                viewButtons: .topBarTrailing
            )
            .placeMenuButton()
            .quickCapture(session: session, newNote: newNote, place: .tasks)
            .navigationDestination(for: PhoneTasksRoute.self) { route in
                Group {
                    switch route {
                    case .view(let kind):
                        if let model = views[kind] {
                            DetachedViewScreen(session: session, model: model) { notePath, line in
                                openNote(notePath, line: line, under: [.view(kind)])
                            }
                        }
                    case .note:
                        PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                    case .habit(let habit):
                        HabitDetailView(session: session, path: habit) { notePath in
                            openNote(notePath, line: nil, under: [.habit(habit)])
                        }
                        .id(habit)
                        .navigationTitle("Habit")
                        .navigationBarTitleDisplayMode(.inline)
                        .flatBar()
                    }
                }
                .flatBack()
            }
        }
        .onChange(of: returned) { path = [] }
        .onChange(of: path.last) { if path.last != .note { memory.record(nil, for: .tasks) } }
        .onChange(of: isActive) {
            if isActive, memory.path(for: .tasks) != nil, path.last != .note { path.append(.note) }
        }
        // The note of the place is gone: back to where it was opened from.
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

/// What the tasks of the phone push.
enum PhoneTasksRoute: Hashable {
    case view(NewViewKind)
    case note
    /// The detail of the habit of a note.
    case habit(String)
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

/// When a place that shows one note opens it again: when it is chosen, and on a tap on it while it is active.
private struct PlaceVisit: Hashable {
    let isActive: Bool
    let returned: Int
    var path: String?
}

/// Today: the daily note, created when it is missing (the same as the command on the Mac). It is opened again every
/// time the place is chosen, so it is today's note after midnight too.
struct PhoneTodayTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    let newNote: NewNotePlace
    let returned: Int
    let chosen: Int
    @State private var failed = false
    @State private var served = 0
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
                        .environment(\.placeName, session.isTodaysNoteShown ? String(localized: "Today") : nil)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .placeMenuButton()
            .quickCapture(session: session, newNote: newNote, place: .today)
            .flatBar()
        }
        .task(id: PlaceVisit(isActive: isActive, returned: returned)) {
            guard isActive else { return }
            failed = false
            let asked = chosen != served
            served = chosen
            let path = await OpenOwner.run(owner) { await session.openDailyNote(forWriting: asked) }
            guard !Task.isCancelled else { return }
            failed = path == nil
        }
    }
}

/// Home: the home page of the vault, as the Home button of the Mac.
struct PhoneHomeTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    let newNote: NewNotePlace
    let returned: Int

    var body: some View {
        NavigationStack {
            PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                .environment(\.placeName, session.isHomeNoteShown ? String(localized: "Home") : nil)
                .navigationBarTitleDisplayMode(.inline)
                .placeMenuButton()
                .quickCapture(session: session, newNote: newNote, place: .home)
        }
        .task(id: PlaceVisit(isActive: isActive, returned: returned, path: session.homeButtonPath)) {
            guard isActive, let path = session.homeButtonPath else { return }
            session.openFromList(path, besideList: false) { session.openHomeNote() }
        }
    }
}
