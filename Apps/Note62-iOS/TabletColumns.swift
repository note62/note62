import EditorKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

extension EnvironmentValues {
    /// How much of the note area the column of a place lies over, at its left (iPad in portrait).
    @Entry var noteCoveredWidth: CGFloat = 0
}

// The wide window of the iPad (docs/09, "iPad"): the rail, the column of the place chosen there and the note. In
// landscape the column is beside the note; in portrait it slides over it and hides once something is chosen.

extension EnvironmentValues {
    /// The bar of the note has the path of its folder on the left (beside the rail).
    @Entry var noteBarShowsPath = false
}

/// What the detail of a habit is shown for.
private struct HabitShown: Hashable {
    let path: String
}

/// What the entries of a journal are shown for.
private struct JournalShown: Hashable {
    let path: String
}

struct TabletLayout: View {
    let session: VaultSession
    let model: AppModel
    let host: PreviewHost
    @Binding var mode: ViewMode
    let search: VaultSearchModel
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    /// A column that lies over the note is on screen.
    @Binding var columnShown: Bool
    /// What the column of tasks shows.
    @Binding var tasksPlace: TasksPlace
    /// The column beside the note is hidden (kept with the window).
    @Binding var columnHidden: Bool
    /// Told to the window, whose menu of the hardware keyboard can hide a column only when it is beside the note.
    @Binding var columnIsBeside: Bool
    @Binding var wantsSearchFocus: Bool
    let choose: (RailItem) -> Void
    let openTag: (String) -> Void
    /// The window without what the keyboard takes: it must not turn portrait into landscape.
    @State private var windowSize = CGSize.zero
    /// The habit whose detail lies over the note.
    @State private var habit: HabitShown?
    /// The journal whose entries lie over the note.
    @State private var journal: JournalShown?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themePalette) private var palette

    private var isBeside: Bool {
        TabletColumnArrangement.isBeside(width: windowSize.width, height: windowSize.height)
    }

    var body: some View {
        let beside = isBeside
        let width = TabletColumnArrangement.columnWidth
        let onScreen = TabletColumnArrangement.isOnScreen(beside: beside, shown: columnShown, hidden: columnHidden)
        HStack(spacing: 0) {
            TabletRail(session: session, section: section, columnShown: onScreen, choose: chooseOnRail)
                .tabletRailBackground(columnShown: onScreen)
                .zIndex(1)
                .accessibilitySortPriority(3)
            ZStack(alignment: .leading) {
                NavigationStack {
                    NoteOrView(session: session, host: host, mode: $mode)
                        .environment(\.noteBarShowsPath, true)
                        .environment(\.noteCoveredWidth, !beside && columnShown ? width : 0)
                        .toolbar {
                            if beside {
                                FlatToolbarItem(placement: .topBarLeading) { columnButton }
                            }
                        }
                        .navigationDestination(item: $habit) { shown in
                            HabitDetailView(session: session, path: shown.path) { notePath in
                                habit = nil
                                session.openFromList(notePath, besideList: false) { session.open(notePath) }
                            }
                            .id(shown.path)
                            .onAppear(perform: noteWasCovered)
                            .navigationTitle("Habit")
                            .navigationBarTitleDisplayMode(.inline)
                            .flatBar()
                            .flatBack()
                        }
                        .navigationDestination(item: $journal) { shown in
                            JournalScreen(
                                session: session, path: shown.path, onShown: noteWasCovered,
                                open: { entry in
                                    journal = nil
                                    session.openFromList(entry, besideList: false) { session.open(entry) }
                                }, moved: { journal = $0.map(JournalShown.init) }
                            )
                            .id(shown.path)
                            .flatBack()
                        }
                }
                .padding(.leading, beside && onScreen ? width : 0)
                .accessibilityHidden(!beside && columnShown)
                .accessibilitySortPriority(1)
                if !beside && columnShown {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .onTapGesture { columnShown = false }
                        .accessibilityLabel(Text("Close"))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(.default) { columnShown = false }
                        .transition(.opacity)
                }
                if onScreen {
                    placeColumn
                        .frame(width: width)
                        .sidebarPartBackground(.sidebar)
                        .overlay(alignment: .trailing) {
                            WindowLine(.vertical, palette: palette).ignoresSafeArea()
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityAction(.escape) { columnShown = false }
                        .accessibilitySortPriority(2)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                }
            }
            .animation(.easeOut(duration: 0.2), value: columnShown)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: columnHidden)
        }
        .background {
            Color.clear
                .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { windowSize = $0 })
                .ignoresSafeArea()
        }
        .environment(\.listsBesideNote, beside && onScreen)
        .onChange(of: beside, initial: true) { columnIsBeside = beside }
        // Anything else asked for takes the place of the detail of a habit and of a journal.
        .onChange(of: session.placeShownCount) {
            habit = nil
            journal = nil
        }
        .onChange(of: isNoteCovered, initial: true) { _, covered in if !covered { session.noteIsOnScreen = true } }
        // ⌘K and a tag ask for the search field, which is in the column.
        .onChange(of: wantsSearchFocus) { if wantsSearchFocus && beside { columnHidden = false } }
        // Rename, move, delete and pin of the notes and folders of the tree.
        .itemManagement(session)
    }

    private var isNoteCovered: Bool { habit != nil || journal != nil }

    /// What lies over the note is on screen now: the journal of the note counts as left. Not before, or the
    /// journal of an entry could close on the way to its own page.
    private func noteWasCovered() {
        if isNoteCovered { session.noteIsOnScreen = false }
    }

    private var columnButton: some View {
        Button(columnHidden ? "Show Sidebar" : "Hide Sidebar", icon: columnHidden ? .leftPanelOpen : .leftPanelClose) {
            columnHidden.toggle()
        }
    }

    private func chooseOnRail(_ item: RailItem) {
        columnHidden = TabletColumnArrangement.staysHidden(afterChoosing: item, hidden: columnHidden, beside: isBeside)
        choose(item)
    }

    /// A choice in the column: the note is shown, and a column over it goes.
    private var chosen: Binding<NavigationSplitViewColumn> {
        Binding(
            get: { column },
            set: {
                column = $0
                if $0 == .detail { columnShown = false }
            })
    }

    @ViewBuilder private var placeColumn: some View {
        switch section {
        case .notes:
            VStack(spacing: 0) {
                NavigationStack {
                    PhoneNotesTreeScreen(
                        session: session, folder: $folder, section: $section, column: chosen, offersRoot: false
                    )
                    .clearPageOverGradient()
                }
                TabletNotesFooter(session: session, model: model)
            }
        case .tasks:
            tasks
        case .journals:
            NavigationStack {
                JournalsColumn(
                    session: session, selected: journal?.path,
                    open: {
                        habit = nil
                        journal = JournalShown(path: $0)
                        chosen.wrappedValue = .detail
                    }
                )
                .clearPageOverGradient()
            }
        case .tags:
            NavigationStack {
                TagsColumn(session: session, openTag: openTag)
                    .quickCapture(session: session, newNote: newNotePlace)
                    .clearPageOverGradient()
            }
        case .search:
            NavigationStack {
                TabletSearchColumn(session: session, search: search, column: chosen, wantsFocus: $wantsSearchFocus)
                    .clearPageOverGradient()
            }
        case .favorites:
            NavigationStack { TabletFavoritesColumn(session: session, column: chosen).clearPageOverGradient() }
        case .recent:
            NavigationStack {
                RecentNotesColumn(session: session) { chosen.wrappedValue = .detail }.clearPageOverGradient()
            }
        case .views:
            NavigationStack { TabletViewsColumn(session: session, column: chosen).clearPageOverGradient() }
        }
    }

    /// The list of the views; the tasks of a view open over it, inside the column. Everything else opens beside it.
    private var tasks: some View {
        NavigationStack(path: $tasksPlace.path) {
            TaskViewsList(session: session, selected: selectedInTasks, open: openInTasks)
                .quickCapture(session: session, newNote: newNotePlace)
                .clearPageOverGradient()
                .navigationDestination(for: TasksRoute.self) { route in
                    if case .view(let kind) = route {
                        TasksView(
                            session: session, kind: kind,
                            open: { row in
                                session.openFromList(row.notePath, besideList: isBeside) {
                                    session.open(row.notePath, line: .disk(DiskLine(row.line)))
                                }
                                chosen.wrappedValue = .detail
                            },
                            openHabit: { openInTasks(.habit($0.path)) },
                            selectedHabit: habit?.path
                        )
                        .environment(\.taskLinkOpenedNote) { chosen.wrappedValue = .detail }
                        .id(kind)
                        .quickCapture(session: session, newNote: newNotePlace)
                        .clearPageOverGradient()
                        .flatBack()
                    }
                }
        }
        .modifier(TasksDayChange(session: session, place: $tasksPlace))
    }

    /// The row of what is beside the column, otherwise the view opened last in it.
    private var selectedInTasks: TasksRoute {
        if let habit { return .habit(habit.path) }
        if let name = session.openView?.name { return .saved(name) }
        return NewViewKind.listedTaskViews.first(where: session.isFixedViewActive).map(TasksRoute.fixed)
            ?? tasksPlace.marked
    }

    private func openInTasks(_ route: TasksRoute) {
        switch route {
        case .view: tasksPlace.path = [route]
        case .fixed(let kind):
            session.openFixedView(kind)
            chosen.wrappedValue = .detail
        case .saved(let name):
            session.openSavedView(name)
            chosen.wrappedValue = .detail
        case .habit(let path):
            journal = nil
            habit = HabitShown(path: path)
            chosen.wrappedValue = .detail
        case .note: break
        }
    }

    private var newNotePlace: NewNotePlace {
        NewNotePlace(folder: folder) { make in
            let created = await make()
            if created != nil { chosen.wrappedValue = .detail }
            return created != nil
        }
    }
}

/// Trash and the vaults, at the foot of the column of Notes.
struct TabletNotesFooter: View {
    let session: VaultSession
    let model: AppModel
    @State private var trashBrowser: TrashModel?
    @State private var managingVaults = false
    /// What the sheet of the vaults asked for, done once it is gone.
    @State private var afterSheet: (() -> Void)?
    @Environment(\.themePalette) private var palette
    @Environment(\.itemActions) private var actions

    var body: some View {
        VStack(spacing: 0) {
            WindowLine(palette: palette)
            Button {
                trashBrowser = session.makeTrashModel()
            } label: {
                row(Text("Trash"), icon: .trash)
            }
            .buttonStyle(.plain)
            Menu {
                vaultMenu
            } label: {
                row(Text(verbatim: session.vault.name), icon: .vault, trailing: .chevronsUpDown)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Vault"))
            .accessibilityValue(Text(verbatim: session.vault.name))
        }
        .foregroundStyle(palette.text)
        .background(palette.underGradient(palette.chrome))
        .sheet(item: $trashBrowser) { model in
            TrashSheet(model: model) { trashBrowser = nil }
                .onDialogPalette()
        }
        .sheet(isPresented: $managingVaults, onDismiss: runAfterSheet) {
            ManageVaultsSheet(session: session, model: model) { afterSheet = $0 }
                .onDialogPalette()
        }
    }

    private func row(_ title: Text, icon: AppIcon, trailing: AppIcon? = nil) -> some View {
        HStack(spacing: 10) {
            AppIconView(icon).foregroundStyle(palette.accentText).iconColumn().accessibilityHidden(true)
            title.lineLimitForTextSize()
            Spacer(minLength: 4)
            if let trailing { AppIconView(trailing).foregroundStyle(palette.muted).accessibilityHidden(true) }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var vaultMenu: some View {
        ForEach(model.listedRecents) { recent in
            vaultButton(recent.name, isOpen: recent.id == session.vault.id) { await model.open(recent: recent) }
        }
        ForEach(model.unlistedVaults, id: \.self) { folder in
            vaultButton(folder.lastPathComponent, isOpen: false) { await model.open(folder: folder) }
        }
        Divider()
        Button("Manage Vaults…") {
            model.refreshRecents()
            managingVaults = true
        }
        // Only in a vault with protected notes.
        switch session.locks.state {
        case .notConfigured: EmptyView()
        case .unlocked: Button("Lock Notes") { session.lockNotes() }
        case .locked: Button("Unlock Notes…") { actions.lock(.unlockAll) }
        }
    }

    private func vaultButton(_ name: String, isOpen: Bool, open: @escaping () async -> Void) -> some View {
        Button {
            if !isOpen { Task { await open() } }
        } label: {
            if isOpen {
                Label(name, icon: .check)
            } else {
                Text(verbatim: name)
            }
        }
    }

    private func runAfterSheet() {
        let action = afterSheet
        afterSheet = nil
        action?()
    }
}

/// Search beside the rail: the results of the index with their snippets.
private struct TabletSearchColumn: View {
    let session: VaultSession
    let search: VaultSearchModel
    @Binding var column: NavigationSplitViewColumn
    /// Set by ⌘K: the cursor goes to the field.
    @Binding var wantsFocus: Bool
    @FocusState private var focused: Bool
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.themePalette) private var palette

    var body: some View {
        @Bindable var search = search
        List {
            SearchResultsList(
                search: search,
                open: { result in
                    // A file is shown over the window: no column changes.
                    let isFile = session.opensInViewer(result.path)
                    session.openFromList(result.path, besideList: besideNote) { session.reveal(result.path) }
                    if !isFile { column = .detail }
                })
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.chrome))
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
        .onChange(of: wantsFocus, initial: true) {
            if wantsFocus {
                focused = true
                wantsFocus = false
            }
        }
    }
}

private struct TabletFavoritesColumn: View {
    let session: VaultSession
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            FavoritesSection(session: session) { column = .detail }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.chrome))
        .overlay {
            if case .hidden = session.favoritesSectionContent {
                ContentUnavailableView(
                    "No favorites", icon: .favorite,
                    description: Text("Touch and hold a note to add it to the favorites."))
            }
        }
        .navigationTitle("Favorites")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        // A synchronization or a program may have written the favorites since they were last read.
        .task { await session.refreshFavorites() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await session.refreshFavorites() } }
        }
    }
}

private struct TabletViewsColumn: View {
    let session: VaultSession
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            SavedViewsSection(session: session) { column = .detail }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.chrome))
        .overlay {
            if session.savedViews.isEmpty { ContentUnavailableView("No views", icon: .views) }
        }
        .navigationTitle("Views")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
    }
}
