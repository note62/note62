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
    /// Never a list of Notes (Favorites, Search…): those are chosen in `strip`.
    @Binding var tab: AppPlace
    @Binding var strip: NotesStrip
    @Binding var handoff: String?
    /// Set by ⌘K: Notes shows the list of Search with the cursor in its field.
    @Binding var wantsSearchFocus: Bool
    @State private var memory = NoteTabMemory<AppPlace>()
    @State private var visits = PlaceVisits()
    @AppStorage(PhoneBarChoice.storageKey) private var barChoice = ""
    /// How often the person chose Today: only then its note opens to be written in, not when the place comes back
    /// after a restart.
    @State private var todayChosen = 0
    @State private var keyboardShown = false
    @State private var moreShown = false
    @State private var barHeight: CGFloat = 0
    @State private var noteScreens = PhoneNoteScreens()
    /// The list and the note of Notes, Today and Home.
    @State private var pages = PhonePagesModel()
    /// The window is on screen: only then a note that the app opens slides in.
    @State private var hasStarted = false
    @State private var hasNoDailyNote = false
    @State private var network = PhoneNetwork()
    @State private var bottomInset: CGFloat = 0
    @State private var managingVaults = false
    /// What the sheet of the vaults asked for, done once it is gone.
    @State private var afterSheet: (() -> Void)?
    @State private var trashBrowser: TrashModel?
    @State private var lockFlow: LockFlow?
    @Environment(NotesDialogsModel.self) private var dialogs
    @Environment(SidePanelModel.self) private var panel
    @Environment(WindowSheets.self) private var sheets
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var places: [AppPlace] {
        PhoneBarChoice(stored: barChoice)
            .bar(hasHomePage: session.homeButtonPath != nil, dailyNotes: session.dailyNotesEnabled)
    }

    private var placesOfMore: [AppPlace] {
        PhoneBarChoice(stored: barChoice)
            .more(hasHomePage: session.homeButtonPath != nil, dailyNotes: session.dailyNotesEnabled)
    }

    private var syncNeedsAttention: Bool {
        guard let sync = session.sync else { return false }
        return MenuSyncState(indicator: sync.indicator, needsDecision: sync.firstSyncQuestion != nil).needsAttention
    }

    /// The bar is on screen: not under the keyboard, and the selection of notes has a bar of its own at the bottom.
    private var showsBar: Bool { !keyboardShown && !dialogs.isSelecting }

    private var showsStatus: Bool { showsBar && PhoneStatusLine.fits(bottomInset: bottomInset) }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    ForEach(AppPlace.allCases, id: \.self) { place in
                        if place == tab.screen || visits.visited.contains(place) { shown(place) }
                    }
                }
                if showsBar {
                    PlaceBar(
                        places: places, active: moreShown ? nil : strip.marked(on: tab, bar: places), choose: choose,
                        needsAttention: syncNeedsAttention, openMore: openMore
                    )
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { barHeight = $0 }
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
            .accessibilityHidden(moreShown)
            MoreLayer(
                session: session, model: model, places: placesOfMore, isShown: moreShown, barHeight: barHeight,
                close: closeMore, choose: perform)
        }
        // The sheet belongs to the bar: the keyboard or another way to a place closes it.
        .onChange(of: showsBar) { if !showsBar { closeMore() } }
        .environment(noteScreens)
        .environment(\.showsBarStatus, showsStatus)
        .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.bottom) { bottomInset = $0 }
        .task { await network.watch() }
        .onAppear {
            visits.visit(tab)
            followPlace(animated: false)
            Task { hasStarted = true }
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
        .sheet(isPresented: $managingVaults, onDismiss: runAfterSheet) {
            ManageVaultsSheet(session: session, model: model) { afterSheet = $0 }.onDialogPalette()
        }
        .sheet(item: $trashBrowser) { model in
            TrashSheet(model: model) { trashBrowser = nil }.onDialogPalette()
        }
        .sheet(item: $lockFlow) { flow in
            LockFlowSheet(session: session, flow: flow) { lockFlow = nil }.onDialogPalette()
        }
        // A home page or the daily notes turned off take their place with them.
        .onChange(of: [session.homeButtonPath != nil, session.dailyNotesEnabled]) {
            tab = tab.available(hasHomePage: session.homeButtonPath != nil, dailyNotes: session.dailyNotesEnabled)
        }
        // Every place gets its own note back (nothing typed is lost: the open one is written first).
        .onChange(of: tab) { _, new in
            closeMore()
            visits.visit(new)
            session.openNote?.saveNow()
            // A note opened from outside while another place was shown belongs to Notes now.
            if new == .notes, let path = handoff { memory.park(path, line: nil, for: .notes) }
            handoff = nil
            restoreNote(for: new)
            // A note made in Notes while another place was on screen is waiting in its stack.
            if new == .notes, memory.path(for: .notes) != nil { column = .detail }
            if new == .notes { session.expandFolderOfMarkedNote() }
            followPlace(animated: false)
        }
        // ⌘K, from a note and from another place too.
        .onChange(of: wantsSearchFocus, initial: true) {
            guard wantsSearchFocus else { return }
            // The selection of notes takes the place of the whole screen.
            dialogs.finishSelecting()
            closeMore()
            strip.select(.search)
            showNotesList()
            tab = .notes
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
            followPlace(animated: hasStarted)
        }
        .onChange(of: pages.front) { frontChanged() }
        .onChange(of: dialogs.isSelecting, initial: true) {
            if dialogs.isSelecting { pages.holds.insert(.selection) } else { pages.holds.remove(.selection) }
        }
        .task(id: ShownNote(place: tab, exists: hasNote)) { await followNote() }
        .modifier(HomeOpening(session: session, isActive: tab == .home, returned: visits.returns[.home, default: 0]))
        .modifier(
            TodayOpening(
                session: session, isActive: tab == .today, returned: visits.returns[.today, default: 0],
                chosen: todayChosen, owner: owner(for: .today), failed: $hasNoDailyNote))
    }

    /// One place; hidden, it takes neither touches nor VoiceOver.
    private func shown(_ place: AppPlace) -> some View {
        content(of: place)
            .environment(\.openOwner, owner(for: place))
            .environment(\.phonePlace, place)
            .environment(\.isPlaceShown, tab.screen == place)
            .opacity(tab.screen == place ? 1 : 0)
            .allowsHitTesting(tab.screen == place)
            .accessibilityHidden(tab.screen != place)
            .zIndex(tab.screen == place ? 1 : 0)
    }

    @ViewBuilder private func content(of place: AppPlace) -> some View {
        let returned = visits.returns[place, default: 0]
        switch place {
        case .notes:
            NotesSplitView(
                session: session, host: host, mode: $mode, place: tab, pages: pages, hasNoDailyNote: hasNoDailyNote,
                noteOwner: owner(for: tab), folder: $folder, section: $section, column: $column,
                visibility: $visibility,
                lists: NotesListsState(strip: $strip, search: search, wantsSearchFocus: $wantsSearchFocus)
            )
            .environment(pages)
            .environment(\.rowsHaveSwipes, false)
        case .tasks:
            PhoneTasksTab(
                session: session, host: host, mode: $mode, isActive: tab == .tasks, memory: $memory,
                newNote: newNotePlace, returned: returned)
        case .journals:
            PhoneJournalsTab(
                session: session, host: host, mode: $mode, isActive: tab == .journals, memory: $memory,
                returned: returned)
        // Parts of Notes.
        case .today, .home, .favorites, .recent, .tags, .views, .search: EmptyView()
        }
    }

    private func choose(_ place: AppPlace) {
        if place == .today { todayChosen += 1 }
        switch strip.tap(place, on: tab, bar: places) {
        case .otherPlace:
            if !visits.choose(place, active: tab) { tab = place }
        case .notesAsLeft: tab = .notes
        case .notesList:
            showNotesList()
            tab = .notes
        }
    }

    /// The note of Notes gives way to the list and stays the open one; what was just typed is written first. In a wide
    /// window (a large phone in landscape) the list is beside the note, which then stays.
    private func showNotesList() {
        session.openNote?.saveNow()
        section = .notes
        if sizeClass == .regular {
            if visibility == .detailOnly { visibility = .all }
        } else {
            memory.record(nil, for: .notes)
            column = .sidebar
        }
    }
}

/// What decides whether there is something to the right of the lists of Notes.
private struct ShownNote: Hashable {
    let place: AppPlace
    let exists: Bool
}

// The list and the note of Notes, Today and Home: the place and the column of the window say which one is in front, and
// a finger or a button that changed it says it back to them.
extension PhoneTabs {
    private var hasNote: Bool { session.openNotePath != nil || session.openView != nil }

    private func followPlace(animated: Bool) {
        pages.follow(tab, showsNote: column == .detail, hasNote: hasNote, animated: animated)
        // There is nothing to show: the next note opened has to change the column again.
        if tab == .notes, column == .detail, pages.front == .list { column = .sidebar }
    }

    private func frontChanged() {
        guard tab.screen == .notes else { return }
        let shown = pages.place(after: tab)
        if shown != tab {
            // The list beside Today or Home comes to Notes as it is, without the note that Notes was left at.
            memory.record(nil, for: .notes)
            tab = shown
        }
        if shown == .notes { column = pages.front == .list ? .sidebar : .detail }
    }

    /// The note may be closed for a moment while its file is encrypted or moved, so its screen waits before it gives way.
    private func followNote() async {
        guard tab == .notes, pages.hasContent != hasNote else { return }
        if !hasNote, pages.front == .content {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
        }
        pages.hasContent = hasNote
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

    private func openMore() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        model.refreshRecents()
        withAnimation { moreShown = true }
    }

    private func closeMore() {
        guard moreShown else { return }
        withAnimation { moreShown = false }
    }

    private func perform(_ choice: MoreChoice) {
        switch choice {
        case .openVault(let open): Task { await open() }
        case .manageVaults: managingVaults = true
        case .place(let place): choose(place)
        case .agent: panel.toggle(.agent)
        case .sync: sheets.shown = .sync
        case .trash: trashBrowser = session.makeTrashModel()
        case .lockNotes: session.lockNotes()
        case .unlockNotes: lockFlow = .unlockAll
        case .settings: sheets.shown = .settings(start: nil)
        }
    }

    private func runAfterSheet() {
        let action = afterSheet
        afterSheet = nil
        action?()
    }
}

/// Whether the note at `path` is the open one (a path that is not a note in the vault is refused by the session).
@MainActor
func opened(_ path: String, in session: VaultSession) -> Bool {
    guard let open = session.openNotePath else { return false }
    return VaultPath.normalized(open) == VaultPath.normalized(path)
}
