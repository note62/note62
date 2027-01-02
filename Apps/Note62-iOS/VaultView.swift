import EditorKit
import QuickLook
import SharedUI
import SwiftUI
import VaultKit

extension EnvironmentValues {
    /// The note column is on screen next to the lists (a wide window): a tap on the note it shows opens nothing.
    @Entry var listsBesideNote = false
}

/// An open vault. A wide window of the tablet has the rail, the column of its place and the note; the phone and a
/// narrow window of the tablet have the places of the bottom bar, see docs/09.
struct VaultView: View {
    let session: VaultSession
    let model: AppModel
    /// The folder of the note opened last (`""` is the top level of the vault).
    @State private var folder = ""
    @State private var section = ContentSection.notes
    @State private var column = NavigationSplitViewColumn.sidebar
    @State private var visibility = NavigationSplitViewVisibility.automatic
    @AppStorage("viewMode") private var mode = ViewMode.editor
    @AppStorage(EditorPreferences.strictLineBreaksKey) private var strictLineBreaks = false
    @State private var host = PreviewHost()
    @State private var search: VaultSearchModel
    @State private var phoneTab = AppPlace.notes
    @SceneStorage("scene.place") private var storedPlace = ""
    /// The list of Notes in the phone layout. The last choice is kept on the device; windows do not change each other.
    @State private var strip = NotesStrip(
        stored: UserDefaults.standard.string(forKey: NotesStrip.storageKey) ?? "")
    /// The order of the files of a folder, the setting of the sort menu of Notes.
    @AppStorage(TreeSortMenu.key) private var sortRaw = TreeSortOrder.nameAscending.rawValue
    /// The note an intent opened while another tab of the phone was shown, until the Notes tab takes it.
    @State private var handoff: String?
    @State private var overlay: TabletOverlay?
    /// The name dialog of a note from a template, asked for by the menu of the hardware keyboard.
    @State private var templateNote: NewItemModel?
    @State private var dailyFailed = false
    /// The column of the tablet that lies over the note (portrait), and whether ⌘K asks for the search field.
    @State private var columnShown = false
    /// What the column of tasks shows; a tap on Tasks in the rail chooses Today (#1330).
    @State private var tasks = TasksPlace()
    /// The column beside the note that the user hid, kept with the window, and whether the column is beside it now.
    @SceneStorage("tablet.columnHidden") private var columnHidden = false
    @State private var columnIsBeside = false
    @State private var wantsSearchFocus = false
    @State private var windowCount = NoteWindows.count
    @State private var metrics = NoteColumnMetrics()
    @State private var dialogs = NotesDialogsModel()
    @State private var noteRequests = NoteColumnRequests()
    @State private var agent: AgentSheetHost
    @State private var panel = SidePanelModel()
    @State private var window = WindowHandle()
    @State private var sheets = WindowSheets()
    /// The attachment shown by Quick Look, and why an attachment could not be opened.
    @State private var attachmentPreview: URL?
    @State private var protectedAttachment: ProtectedAttachment?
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
    @Environment(QuickCaptureHost.self) private var captures
    /// The device, for what a narrow window does not change (the menu of the hardware keyboard).
    private let isPhone = UIDevice.current.userInterfaceIdiom == .phone

    init(session: VaultSession, model: AppModel) {
        self.session = session
        self.model = model
        _search = State(initialValue: VaultSearchModel(session: session))
        _agent = State(initialValue: AgentSheetHost(session: session))
    }

    /// The layout of the iPhone: on the phone whatever its orientation, on the tablet in a narrow window.
    private var usesPhoneLayout: Bool { isPhone || sizeClass == .compact }

    /// The layout of the window, with what keeps it on the open note.
    private var layout: some View {
        Group {
            if usesPhoneLayout {
                PhoneTabs(
                    session: session, model: model, host: host, mode: $mode, search: search, folder: $folder,
                    section: $section, column: $column, visibility: $visibility, tab: $phoneTab, strip: $strip,
                    handoff: $handoff, wantsSearchFocus: $wantsSearchFocus)
            } else {
                TabletLayout(
                    session: session, model: model, host: host, mode: $mode, search: search, folder: $folder,
                    section: $section, column: $column, columnShown: $columnShown, tasksPlace: $tasks,
                    columnHidden: $columnHidden, columnIsBeside: $columnIsBeside,
                    wantsSearchFocus: $wantsSearchFocus, choose: choose, openTag: showTag
                )
                .environment(\.showsTagInColumn, showTag)
            }
        }
        // The list of notes follows the note that was opened from a link or from the search; the tree of the phone
        // expands its folder.
        .onChange(of: session.openNotePath) {
            guard !dialogs.isSelecting else { return }
            if let path = session.openNotePath, !usesPhoneLayout || phoneTab == .notes {
                folder = VaultPath.parent(of: path)
                session.expandFolders(through: folder)
            }
        }
        .onChange(of: folder, initial: true) { session.expandFolders(through: folder) }
        // Another place of the rail ends the selection of notes; a rotation or a resize keeps it.
        .onChange(of: section) { if section != .notes { dialogs.finishSelecting() } }
        // A window of the tablet that gets narrow or wide again keeps what it shows.
        .onChange(of: usesPhoneLayout) { _, narrow in resize(narrow: narrow) }
        .onChange(of: strip) { UserDefaults.standard.set(strip.stored, forKey: NotesStrip.storageKey) }
        .onChange(of: phoneTab) { storedPlace = usesPhoneLayout ? phoneTab.stored : "" }
        .onChange(of: usesPhoneLayout) { storedPlace = usesPhoneLayout ? phoneTab.stored : "" }
        // The folder of the list follows a rename or a move, and gives way to its parent when it is deleted.
        .onChange(of: session.pathChange.revision) { folder = session.pathChange.followed(folder: folder) }
    }

    var body: some View {
        // A stack, not a group: what hangs on it stays when a rotation or a resize swaps the layout inside.
        ZStack { layout }
            // Innermost, so that the dialogs get what the window puts in the environment below.
            .notesDialogs(dialogs, of: session)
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
            .environment(dialogs)
            .modifier(JournalExportSupport(session: session, host: host))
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
            .templateNoteSheet($templateNote, session: session) { make in
                let created = await make()
                if created != nil { showNote() }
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
                    case .note: showNote()
                    case .file(let path): chosenFile = path
                    case .nothing: break
                    }
                }
                .onDialogPalette()
            }
            .onChange(of: HomeScreenInbox.shared.ready(for: windowID), initial: true) { carryOutHomeAction() }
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
            .quickLookPreview($attachmentPreview)
            .sheet(item: $protectedAttachment) {
                ProtectedAttachmentSheet(session: session, path: $0.path).onDialogPalette()
            }
            .attachmentAlerts(session: session)
            .unmarkedJournalsAlert(session)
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
            // Outermost, so that the long-press menus of the sheets find it too.
            .modifier(FilePrintSupport(session: session, host: host))
    }
}

/// The protected attachment that is shown.
private struct ProtectedAttachment: Identifiable {
    let path: String

    var id: String { path }
}

/// The sheets of the window that a shortcut opens.
enum TabletOverlay: String, Identifiable {
    case quickOpen

    var id: String { rawValue }
}

extension VaultView {
    /// A tap on an item of the rail.
    private func choose(_ item: RailItem) {
        columnShown = TabletColumnArrangement.isShown(
            afterChoosing: item, shown: columnShown, section: section, tasks: tasks)
        if item == .tasks { tasks.showToday() }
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
            section = target
            if target == .notes { session.expandFolderOfMarkedNote() }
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

    /// Shows the attachment in Quick Look, a protected one from memory (what to open is decided by
    /// `VaultSession.attachmentOpening`).
    private func openAttachment(_ path: String) {
        let opening = session.attachmentOpening(for: path)
        switch opening {
        case .file(let url): attachmentPreview = url
        case .protected(let stored): protectedAttachment = ProtectedAttachment(path: stored)
        case .locked, .missing: attachmentIssue = opening
        }
    }

    /// The note the settings of the agent asked for, in the editor, once their sheets are gone.
    private func openAgentNote() {
        guard let path = agent.noteToOpen else { return }
        agent.noteToOpen = nil
        session.open(path)
        mode = .editor
        if usesPhoneLayout {
            handoff = path
            phoneTab = .notes
        }
        folder = VaultPath.parent(of: path)
        column = .detail
        columnShown = false
    }

    /// What was opened by a shortcut or a dialog comes on screen.
    private func showNote() {
        column = .detail
        columnShown = false
        if usesPhoneLayout && !isPhone && phoneTab != .notes {
            handoff = session.openNotePath
            phoneTab = .notes
        }
    }

    private func resize(narrow: Bool) {
        let showsNote = session.openNotePath != nil || session.openView != nil
        if narrow {
            phoneTab = TabletResize.place(for: section, showsNote: showsNote)
            if let list = NotesSection(column: section) { strip.select(list) }
        } else if let shown = TabletResize.section(for: phoneTab, list: strip.selected) {
            section = shown
        }
        column = showsNote ? .detail : .sidebar
        columnShown = false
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
        if let place = SceneOpenedNotes.takePlace(session), usesPhoneLayout {
            phoneTab = place
            return
        }
        let target = OpenedNoteDestination.destination(isPhone: usesPhoneLayout, notesTabSelected: phoneTab == .notes)
        // The Tasks and Search tabs do not push an editor for a note opened from outside: go to Notes.
        if target.selectsNotesTab {
            // The Notes tab gets the note before it is chosen, or it would bring back the note it showed last.
            handoff = session.openNotePath
            phoneTab = .notes
            if let path = session.openNotePath { folder = VaultPath.parent(of: path) }
        }
        if target.showsNote {
            column = .detail
            columnShown = false
        }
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
            isFavorite: session.openNotePath.map(session.isFavorite) ?? false,
            isColumnHidden: columnHidden)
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
            showNote()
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
            hasProperties: session.openNote?.isPlainText == false,
            canHideColumn: !usesPhoneLayout && columnIsBeside)
    }

    /// The shortcuts that act on the vault or the open note besides moving through it.
    private func performOnVault(_ shortcut: TabletShortcut) {
        switch shortcut {
        case .newWindow, .openNoteInNewWindow: openWindow(withNote: shortcut == .openNoteInNewWindow)
        case .openVault: chooseFolder(create: false)
        case .favorite: if let path = session.openNotePath { session.toggleFavorite(path) }
        case .lockAll: session.lockNotes()
        case .toggleSidebar: columnHidden.toggle()
        case .agent: panel.toggle(.agent)
        case .outline: togglePanel(.outline)
        case .links: togglePanel(.links)
        case .properties: togglePanel(.properties)
        case .settings: sheets.shown = .settings(start: nil)
        case .attachment: session.openNote?.editor.requestAttachmentPicker()
        case .print:
            showNote()
            noteRequests.pending = shortcut
        case .archive: archiveOpenNote()
        default: break
        }
    }

    /// In a narrow window the sheet of the note comes up over its column.
    private func togglePanel(_ part: SidePanelPart) {
        if panel.place == .sheet { showNote() }
        panel.toggle(part)
    }

    /// A new window of the vault, with the open note or with none.
    private func openWindow(withNote: Bool) {
        let path = withNote ? session.openNotePath : nil
        guard !withNote || path != nil else { return }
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

    private var windowID: String { window.scene?.session.persistentIdentifier ?? "" }

    /// An item of the menu of the app icon, once the vault is ready (docs/09). The scan is not one of them.
    private func carryOutHomeAction() {
        guard let action = HomeScreenInbox.shared.ready(for: windowID) else { return }
        HomeScreenInbox.shared.finish(for: windowID)
        switch action {
        case .newTask:
            let text = captures.station(for: session).text
            Task { await text.beginTextFromOutside(.task) }
        case .newNote:
            // A note that cannot be made is said, as with New Note in the app.
            let text = captures.station(for: session).text
            Task {
                await text.newNote {
                    let name = String(localized: "Untitled")
                    guard await session.createNote(named: name, in: folder) != nil else { return false }
                    showInNotes()
                    return true
                }
            }
        case .today:
            Task {
                if await session.openDailyNote() != nil { showInNotes() } else { dailyFailed = true }
            }
        case .scanDocument: break
        }
    }

    /// Brings the note that was just opened on screen, also on the phone, whose note may be under another tab.
    private func showInNotes() {
        if usesPhoneLayout && phoneTab != .notes {
            handoff = session.openNotePath
            phoneTab = .notes
        }
        showNote()
    }

    /// What a shortcut does; the same things the Mac menu does, on the session of this window.
    private func perform(_ shortcut: TabletShortcut) {
        let shown = shownMode
        switch shortcut {
        case .newNote:
            Task {
                let name = String(localized: "Untitled")
                if await session.createNote(named: name, in: folder) != nil { showNote() }
            }
        case .quickOpen:
            overlay = .quickOpen
        case .search:
            if usesPhoneLayout {
                phoneTab = .search
            } else {
                section = .search
                columnShown = true
            }
            wantsSearchFocus = true
        case .closeWindow:
            NoteWindows.close(window)
        case .editorPreview:
            mode = NoteLayoutPolicy.toggledEditorPreview(from: shown)
        case .sideBySide:
            mode = NoteLayoutPolicy.toggledSplit(from: shown, canSplit: canSplit)
        case .back:
            session.goBack()
            showNote()
        case .forward:
            session.goForward()
            showNote()
        case .today:
            Task { if await session.openDailyNote() != nil { showNote() } }
        case .previousDay, .nextDay:
            openAdjacentDay(shortcut == .previousDay ? -1 : 1)
        default:
            performOnVault(shortcut)
        }
    }
}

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
    @Binding var strip: NotesStrip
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

    /// The tree, and the note over it.
    private var stack: some View {
        let path = Binding(
            get: { column == .detail ? [PhoneNoteRoute()] : [] },
            set: { if $0.isEmpty { column = .sidebar } })
        return NavigationStack(path: path) {
            tree.navigationDestination(for: PhoneNoteRoute.self) { _ in noteColumn.flatBack() }
        }
    }

    /// A wide window (a large phone in landscape): the tree beside the note.
    private var columns: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            // Six icons of the strip fit the narrowest column.
            tree.navigationSplitViewColumnWidth(min: 280, ideal: 280, max: 320)
        } detail: {
            noteColumn
        }
    }

    private var tree: some View {
        PhoneNotesTreeScreen(
            session: session, folder: $folder, section: $section, column: $column,
            list: Binding(get: { strip.selected }, set: { strip.select($0) })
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

/// Stands in for the note column of a tab that is not shown: the open note has one editor, in the tab on screen.
struct PhoneNotePlaceholder: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        palette.background.ignoresSafeArea()
    }
}
