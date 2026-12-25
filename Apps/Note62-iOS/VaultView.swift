import EditorKit
import QuickLook
import SharedUI
import SwiftUI
import VaultKit

extension EnvironmentValues {
    /// The note column is on screen next to the lists (a wide window): a tap on the note it shows opens nothing.
    @Entry var listsBesideNote = false
}

/// An open vault: folders, the notes of a folder and the open note. Three columns on the tablet; on the phone
/// (compact width) the places of the bottom bar, see docs/09.
struct VaultView: View {
    let session: VaultSession
    let model: AppModel
    /// The folder whose notes the middle column lists (`""` is the top level of the vault).
    @State private var folder = ""
    @State private var section = ContentSection.notes
    @State private var column = NavigationSplitViewColumn.sidebar
    @State private var visibility = NavigationSplitViewVisibility.automatic
    @AppStorage("viewMode") private var mode = ViewMode.editor
    @AppStorage(EditorPreferences.strictLineBreaksKey) private var strictLineBreaks = false
    @State private var host = PreviewHost()
    @State private var search: VaultSearchModel
    @State private var phoneTab = AppPlace.notes
    /// The order of the files of a folder, the setting of the sort menu of Notes.
    @AppStorage(TreeSortMenu.key) private var sortRaw = TreeSortOrder.nameAscending.rawValue
    /// The note an intent opened while another tab of the phone was shown, until the Notes tab takes it.
    @State private var handoff: String?
    @State private var overlay: TabletOverlay?
    /// The name dialog of a note from a template, asked for by the menu of the hardware keyboard.
    @State private var templateNote: NewItemModel?
    @State private var dailyFailed = false
    @State private var searchRequest = 0
    /// Beside the rail: the list of notes is pushed over the folders, and ⌘K asks for the search field.
    @State private var showsList = false
    @State private var wantsSearchFocus = false
    @State private var windowCount = NoteWindows.count
    @State private var metrics = NoteColumnMetrics()
    @State private var listSelection = ListSelectionHold()
    @State private var drag = DragWatch()
    @State private var noteRequests = NoteColumnRequests()
    @State private var agent: AgentSheetHost
    @State private var panel = SidePanelModel()
    @State private var window = WindowHandle()
    @State private var sheets = WindowSheets()
    /// The attachment shown by Quick Look, and why an attachment could not be opened.
    @State private var attachmentPreview: URL?
    @State private var attachmentIssue: AttachmentOpening?
    /// The file chosen in Quick Open, opened once its sheet is closed.
    @State private var chosenFile: String?
    /// The move of the open note into the archive, asked for by the keyboard, and why it cannot be made.
    @State private var archiving: RefactorModel?
    @State private var archiveFailure: String?
    @State private var archiveUnset = false
    @Environment(\.chooseFolder) private var chooseFolder
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// The phone gets the bottom bar, whatever its orientation; the tablet always the columns (they fold by themselves
    /// in a narrow window).
    private let isPhone = UIDevice.current.userInterfaceIdiom == .phone

    init(session: VaultSession, model: AppModel) {
        self.session = session
        self.model = model
        _search = State(initialValue: VaultSearchModel(session: session))
        _agent = State(initialValue: AgentSheetHost(session: session))
    }

    var body: some View {
        Group {
            if isPhone {
                PhoneTabs(
                    session: session, model: model, host: host, mode: $mode, search: search, folder: $folder,
                    section: $section, column: $column, visibility: $visibility, tab: $phoneTab,
                    handoff: $handoff)
            } else {
                tablet
            }
        }
        .onChange(of: sortRaw, initial: true) {
            session.sortOrder = TreeSortOrder(rawValue: sortRaw) ?? .nameAscending
        }
        .modifier(
            SidePanelPresentation(
                panel: panel, session: session, agent: agent, host: host, mode: shownMode, isPhone: isPhone,
                onSheetDismiss: openAgentNote)
        )
        .safeAreaInset(edge: .top, spacing: 0) { FirstDownloadStrip(service: session.sync) }
        .environment(panel)
        // Here and not on the note column: the pickers, the camera and the scanner stay when that column is rebuilt.
        .attachmentInsertion(session: session)
        // Settings › General and Editor apply to the open vault at once (docs/09).
        .modifier(DefaultViewModeApplier(session: session, viewMode: $mode, appliesToOpenNote: true))
        .onChange(of: strictLineBreaks, initial: true) { host.strictLineBreaks = strictLineBreaks }
        .environment(metrics)
        .environment(listSelection)
        .environment(drag)
        .environment(noteRequests)
        .environment(agent)
        .environment(
            \.openAgentNote,
            EnvironmentAction { path in
                agent.noteToOpen = path
                // The sheet closes and then the note is shown; the panel stays beside it.
                if panel.sheetPart == .agent { panel.close() } else { openAgentNote() }
            }
        )
        .onDisappear { agent.shutdown() }
        .onChange(of: scenePhase) { if scenePhase != .active { agent.saveHistory() } }
        .background(WindowSceneReader(handle: window))
        // The shortcuts of the hardware keyboard and the menu that ⌘ shows (the iPad only).
        .focusedSceneValue(\.tabletScene, isPhone ? nil : tabletScene)
        .templateNoteSheet($templateNote) { make in
            let created = await make()
            if created != nil { column = .detail }
            return created != nil
        }
        .noDailyNoteAlert($dailyFailed)
        .archiveShortcut($archiving, failure: $archiveFailure, in: session)
        .archiveUnsetAlert($archiveUnset)
        // Quick Look cannot come up over a sheet: a file chosen there is opened when the sheet is gone.
        .sheet(item: $overlay, onDismiss: openChosenFile) { _ in
            QuickOpenSheet(session: session, noteIsShown: sizeClass == .regular || column == .detail) { outcome in
                overlay = nil
                switch outcome {
                case .note: column = .detail
                case .file(let path): chosenFile = path
                case .nothing: break
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
            windowCount = NoteWindows.count
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { _ in
            windowCount = NoteWindows.count
        }
        .onReceive(NotificationCenter.default.publisher(for: SceneOpenedNotes.notification)) { notification in
            if notification.object as? VaultSession === session { showOpenedNote() }
        }
        .onAppear {
            showOpenedNote()
            host.showEditor = { mode = .editor }
            // A link to an attachment in a note opens it with Quick Look (docs/05), one to a diagram or data file in
            // the editor.
            session.attachmentOpener = { path in if !session.openInEditor(path) { openAttachment(path) } }
            session.taskTexts = .localized
            agent.followHistoryProtection()
            if let path = session.openNotePath { folder = VaultPath.parent(of: path) }
            #if DEBUG
            // Screenshots: `-N62Column content|detail` starts on that column of the phone stack, `-N62Columns all`
            // shows all three columns of the tablet.
            if UserDefaults.standard.string(forKey: "N62Columns") == "all" { visibility = .all }
            if let name = UserDefaults.standard.string(forKey: "N62Column") {
                column = name == "detail" ? .detail : .content
            }
            #endif
        }
        // The list of notes follows the note that was opened from a link or from the search; the tree of the phone
        // expands its folder.
        .onChange(of: session.openNotePath) {
            guard !listSelection.isSelecting else { return }
            if let path = session.openNotePath, !isPhone || phoneTab == .notes {
                folder = VaultPath.parent(of: path)
                if isPhone { session.expandFolders(through: folder) }
            }
        }
        .onChange(of: folder, initial: true) { if isPhone { session.expandFolders(through: folder) } }
        // The folder of the list follows a rename or a move, and gives way to its parent when it is deleted.
        .onChange(of: session.pathChange.revision) { folder = session.pathChange.followed(folder: folder) }
        .quickLookPreview($attachmentPreview)
        .attachmentAlerts(session: session)
        .alert(
            "The attachment could not be opened",
            isPresented: Binding(get: { attachmentIssue != nil }, set: { if !$0 { attachmentIssue = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            if attachmentIssue == .locked {
                Text("This file is protected and cannot be opened here.")
            } else {
                Text("The attachment is not in the vault any more.")
            }
        }
        // Automatic locking of the protected notes and the cover of the app switcher (docs/16).
        .lockLifecycle(session: session)
        .onChange(of: session.indexRevision) { search.refresh() }
        .onChange(of: session.searchRevision) { search.refresh() }
        // Last, so that the alerts above also find the sheets of the window in the environment.
        .windowSheets(sheets, session: session)
    }
}

/// The sheets of the window that a shortcut opens.
enum TabletOverlay: String, Identifiable {
    case quickOpen

    var id: String { rawValue }
}

extension VaultView {
    /// The rail and the columns beside it; a narrow window keeps the columns without the rail.
    private var tablet: some View {
        let hasRail = sizeClass == .regular
        return HStack(spacing: 0) {
            if hasRail { TabletRail(session: session, section: section, choose: choose) }
            NotesSplitView(
                session: session, model: model, host: host, mode: $mode, search: search, isPhone: false,
                showsNote: true, folder: $folder, section: $section, column: $column, visibility: $visibility,
                searchRequest: searchRequest, hasRail: hasRail, showsList: $showsList,
                wantsSearchFocus: $wantsSearchFocus, openTag: showTag)
        }
    }

    /// A tap on an item of the rail.
    private func choose(_ item: RailItem) {
        switch item {
        case .home:
            guard let path = session.homeButtonPath else { return }
            session.openFromList(path, besideList: true) { session.openHomeNote() }
            column = .detail
        case .today: openToday()
        case .sync: sheets.shown = .sync
        case .settings: sheets.shown = .settings(start: nil)
        default:
            guard let target = item.column else { return }
            // A tap on the place on screen goes back to its first screen.
            if target == .notes && section == .notes { showsList = false }
            section = target
            column = target == .notes && !showsList ? .sidebar : .content
            visibility = .all
        }
    }

    private func openToday() {
        Task {
            let opening = session.beginListOpening(besideList: true)
            guard let path = await session.openDailyNote() else {
                dailyFailed = true
                return
            }
            session.endListOpening(opening, of: path)
            column = .detail
        }
    }

    /// Shows the attachment in Quick Look (what to open is decided by `VaultSession.attachmentOpening`).
    private func openAttachment(_ path: String) {
        let opening = session.attachmentOpening(for: path)
        if case .file(let url) = opening { attachmentPreview = url } else { attachmentIssue = opening }
    }

    /// The note the settings of the agent asked for, in the editor, once their sheets are gone.
    private func openAgentNote() {
        guard let path = agent.noteToOpen else { return }
        agent.noteToOpen = nil
        session.open(path)
        mode = .editor
        if isPhone {
            handoff = path
            phoneTab = .notes
        }
        folder = VaultPath.parent(of: path)
        column = .detail
    }

    private func openChosenFile() {
        if let path = chosenFile { session.open(path) }
        chosenFile = nil
    }

    /// The notes with a tag, in the search of the first column (the tablet; the phone has its Search tab).
    private func showTag(_ name: String) {
        search.query = TagSearch.query(for: name)
        perform(.search)
    }

    /// A note opened by the window itself or by an intent shows in the note column (in a narrow window the columns are
    /// a stack), on the Notes tab of the phone.
    private func showOpenedNote() {
        guard SceneOpenedNotes.take(session) else { return }
        let target = OpenedNoteDestination.destination(isPhone: isPhone, notesTabSelected: phoneTab == .notes)
        // The Tasks and Search tabs do not push an editor for a note opened from outside: go to Notes.
        if target.selectsNotesTab {
            // The Notes tab gets the note before it is chosen, or it would bring back the note it showed last.
            handoff = session.openNotePath
            phoneTab = .notes
            if let path = session.openNotePath { folder = VaultPath.parent(of: path) }
        }
        if target.showsNote { column = .detail }
    }

    private var canSplit: Bool {
        NoteLayoutPolicy.canSplit(isRegularWidth: sizeClass == .regular, columnWidth: metrics.width)
    }

    /// The view mode on screen, which a narrow column may not let be the chosen one.
    private var shownMode: ViewMode {
        NoteLayoutPolicy.shown(mode, isRegularWidth: sizeClass == .regular, columnWidth: metrics.width)
    }

    private var tabletScene: TabletScene {
        TabletScene(
            context: shortcutContext, perform: perform, templates: session.templates,
            newFromTemplate: { templateNote = session.newItemModel(.template($0.path), in: folder) },
            isFavorite: session.openNotePath.map(session.isFavorite) ?? false)
    }

    private func openAdjacentDay(_ days: Int) {
        Task {
            let before = session.editorRequestCount
            guard await session.openAdjacentDailyNote(days) != nil else {
                dailyFailed = true
                return
            }
            // A note that was just created is there to be written in.
            if session.editorRequestCount != before { mode = .editor }
            column = .detail
        }
    }

    private var shortcutContext: TabletShortcutContext {
        TabletShortcutContext(
            hasNote: session.openNote != nil, canGoBack: session.canGoBack, canGoForward: session.canGoForward,
            hasDailyNotes: !session.dailyNoteCommands.isEmpty, windowCount: windowCount, canSplit: canSplit,
            canFavorite: session.canChangeFavorites && session.openNotePath.map(session.canFavorite) == true,
            canArchive: session.openNotePath.map(session.shouldOfferArchive) == true,
            canLock: session.locks.state == .unlocked,
            canPrint: session.openNote.map { NoteExportRules.isOffered(path: $0.path, isPlainText: $0.isPlainText) }
                ?? false,
            canAttach: session.openNote?.isPlainText == false
                && shownMode != .preview,
            hasLinks: session.openNote != nil && !session.showsNonNote,
            hasProperties: session.openNote?.isPlainText == false)
    }

    /// The shortcuts that act on the vault or the open note besides moving through it.
    private func performOnVault(_ shortcut: TabletShortcut) {
        switch shortcut {
        case .newWindow: NoteWindows.open(SceneRestoration(vaultID: session.vault.id, notePath: nil))
        case .openNoteInNewWindow: openNoteInNewWindow()
        case .openVault: chooseFolder(create: false)
        case .favorite: if let path = session.openNotePath { session.toggleFavorite(path) }
        case .lockAll: session.lockNotes()
        case .agent: panel.toggle(.agent)
        case .outline: togglePanel(.outline)
        case .links: togglePanel(.links)
        case .properties: togglePanel(.properties)
        case .settings: sheets.shown = .settings(start: nil)
        case .attachment: session.openNote?.editor.requestAttachmentPicker()
        case .print:
            column = .detail
            noteRequests.pending = shortcut
        case .archive: archiveOpenNote()
        default: break
        }
    }

    /// In a narrow window the sheet of the note comes up over its column.
    private func togglePanel(_ part: SidePanelPart) {
        if panel.place == .sheet { column = .detail }
        panel.toggle(part)
    }

    private func openNoteInNewWindow() {
        guard let path = session.openNotePath else { return }
        NoteWindows.open(SceneRestoration(vaultID: session.vault.id, notePath: path))
    }

    private func archiveOpenNote() {
        guard let path = session.openNotePath else { return }
        switch ArchiveRequest(path: path, in: session) {
        case .move(let model): archiving = model
        case .noFolder: archiveUnset = true
        case .refused(let message): archiveFailure = message
        case .nothing: break
        }
    }

    /// What a shortcut does; the same things the Mac menu does, on the session of this window.
    private func perform(_ shortcut: TabletShortcut) {
        let shown = shownMode
        switch shortcut {
        case .newNote:
            Task {
                let name = String(localized: "Untitled")
                if await session.createNote(named: name, in: folder) != nil { column = .detail }
            }
        case .quickOpen:
            overlay = .quickOpen
        case .search:
            visibility = .all
            column = .sidebar
            searchRequest += 1
            if !isPhone && sizeClass == .regular {
                section = .search
                wantsSearchFocus = true
            }
        case .closeWindow:
            NoteWindows.close(window)
        case .editorPreview:
            mode = NoteLayoutPolicy.toggledEditorPreview(from: shown)
        case .sideBySide:
            mode = NoteLayoutPolicy.toggledSplit(from: shown, canSplit: canSplit)
        case .back:
            session.goBack()
            column = .detail
        case .forward:
            session.goForward()
            column = .detail
        case .today:
            Task { if await session.openDailyNote() != nil { column = .detail } }
        case .previousDay, .nextDay:
            openAdjacentDay(shortcut == .previousDay ? -1 : 1)
        default:
            performOnVault(shortcut)
        }
    }
}

/// The three columns: folders, the notes of a folder (or the tasks) and the note. On the phone this is the Notes
/// tab: the tree and the note, as a stack in a narrow window and beside each other in a wide one.
struct NotesSplitView: View {
    let session: VaultSession
    let model: AppModel
    let host: PreviewHost
    @Binding var mode: ViewMode
    let search: VaultSearchModel
    let isPhone: Bool
    /// Whether the note column shows the editor: only one tab at a time does, because there is one open note.
    let showsNote: Bool
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    @Binding var visibility: NavigationSplitViewVisibility
    /// Counts the requests (⌘K) to put the cursor in the search field of the first column.
    var searchRequest = 0
    /// The rail of the iPad is beside the columns (`railSplit`).
    var hasRail = false
    var showsList: Binding<Bool> = .constant(false)
    var wantsSearchFocus: Binding<Bool> = .constant(false)
    /// Of the window: inside a column of the split view the size class is that of the column.
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Shows the notes with a tag.
    let openTag: (String) -> Void
    @Environment(\.openOwner) private var owner

    var body: some View {
        Group {
            if !isPhone {
                if hasRail { railSplit } else { splitView }
            } else if sizeClass == .compact {
                phoneStack
            } else {
                phoneColumns
            }
        }
        .environment(\.listsBesideNote, sizeClass == .regular)
        // Rename, move, delete and pin of the notes and folders of the lists.
        .itemManagement(session)
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            folderColumn.navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 320)
        } content: {
            contentColumn
        } detail: {
            noteColumn
        }
    }

    /// The phone in a narrow window: the tree, and the note over it.
    private var phoneStack: some View {
        let path = Binding(
            get: { column == .detail ? [PhoneNoteRoute()] : [] },
            set: { if $0.isEmpty { column = .sidebar } })
        return NavigationStack(path: path) {
            tree.navigationDestination(for: PhoneNoteRoute.self) { _ in noteColumn }
        }
    }

    /// The phone in a wide window (a large one in landscape): the tree beside the note.
    private var phoneColumns: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            tree.navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 320)
        } detail: {
            noteColumn
        }
    }

    private var tree: some View {
        PhoneNotesTreeScreen(session: session, folder: $folder, section: $section, column: $column)
    }

    private var folderColumn: some View {
        FolderColumn(
            session: session, model: model, search: search,
            isCompact: sizeClass == .compact, folder: $folder, section: $section, column: $column,
            searchRequest: searchRequest)
    }

    @ViewBuilder var noteColumn: some View {
        if showsNote {
            NoteOrView(session: session, host: host, mode: $mode)
        } else {
            PhoneNotePlaceholder()
        }
    }

    @ViewBuilder var contentColumn: some View {
        switch section {
        case .notes, .search, .favorites, .views:
            NoteListColumn(session: session, folder: folder, column: $column)
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
        case .tags:
            TagsColumn(session: session, openTag: openTag)
                .quickCapture(
                    session: session,
                    newNote: NewNotePlace(folder: folder) { make in
                        // Owned by the tab: a note ready after another tab was chosen only waits for this one.
                        let created = await OpenOwner.run(owner) { await make() }
                        if created != nil { column = .detail }
                        return created != nil
                    }
                )
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
        case .tasks:
            TasksView(
                session: session,
                open: { row in
                    session.openFromList(row.notePath, besideList: sizeClass == .regular) {
                        session.open(row.notePath, line: .disk(DiskLine(row.line)))
                    }
                    column = .detail
                },
                show: { kind in
                    session.openFixedView(kind)
                    column = .detail
                }
            )
            .quickCapture(
                session: session,
                newNote: NewNotePlace(folder: folder) { make in
                    let created = await make()
                    if created != nil { column = .detail }
                    return created != nil
                }
            )
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
        }
    }
}

/// Stands in for the note column of a tab that is not shown: the open note has one editor, in the tab on screen.
struct PhoneNotePlaceholder: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        palette.background.ignoresSafeArea()
    }
}
