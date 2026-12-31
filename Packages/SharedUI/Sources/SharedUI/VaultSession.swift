import EditorKit
import Foundation
import IndexKit
import LockKit
import Observation
import VaultKit

/// A row of the flattened sidebar tree.
public struct TreeRow: Identifiable, Hashable, Sendable {
    public let item: TreeItem
    public let depth: Int
    public let isExpanded: Bool
    /// Folders without visible children have nothing to expand.
    public let isExpandable: Bool

    public var id: String { item.id }

    public init(item: TreeItem, depth: Int, isExpanded: Bool, isExpandable: Bool? = nil) {
        self.item = item
        self.depth = depth
        self.isExpanded = isExpanded
        self.isExpandable = isExpandable ?? (item.isFolder && !item.children.isEmpty)
    }
}

/// What the middle column shows.
public enum NoteState: Equatable, Sendable {
    case none
    case loading(path: String)
    case loaded(path: String, text: String)
    case failed(path: String, NoteFailure)
    /// A locked note (docs/16) while the vault is locked: nothing of its content is in memory.
    case locked(path: String)

    public var path: String? {
        switch self {
        case .none: nil
        case .loading(let path), .loaded(let path, _), .failed(let path, _), .locked(let path): path
        }
    }
}

/// Where the search index of a vault lives.
public enum IndexLocation: Sendable, Equatable {
    /// No index: search and quick open work from the folder tree only (tests, tools).
    case none
    /// The application support folder of the app (`VaultIndex.defaultDirectory(for:)`).
    case standard
    /// This folder: for one vault only, two open vaults cannot share the database of an index.
    case directory(URL)
    /// A folder for each vault in this one, as `standard` has it.
    case directories(URL)
}

/// State of one open vault window: the folder tree, expansion, selection and the open note. Disk access
/// (scanning, reading) runs off the main thread, the watcher keeps the tree current.
@MainActor
@Observable
public final class VaultSession {
    public let vault: Vault
    /// The whole tree (root is `""`); the root itself is not shown.
    public private(set) var root: TreeItem { didSet { observers.files.values.forEach { $0 { _ in false } } } }
    /// Counts what changes how links resolve: the tree and the aliases of the notes (a panel computes again).
    public internal(set) var linkRevision = 0
    /// Visible rows of the tree, derived from ``root`` and ``expanded``.
    public private(set) var rows: [TreeRow] = []
    public internal(set) var expanded: Set<String> = []
    /// Selected sidebar item (a folder or a note); set from elsewhere (a tab, a link) it is the only one selected.
    public internal(set) var selection: String? {
        didSet { if items.treeSelection.cursor != selection { items.treeSelection = TreeSelection(single: selection) } }
    }
    /// The attachment (an image or a PDF) shown in the middle column instead of the note; `nil` shows the note.
    public internal(set) var openAttachmentPath: String? {
        willSet { if newValue != nil { commitPendingForms() } }
        didSet { attachmentPlaceDidChange() }
    }
    /// Counts the changes of the file of ``openAttachmentPath``: a view that holds its content loads it again.
    public internal(set) var attachmentGeneration = 0
    /// A file from outside the vault (from Finder) shown read-only over the tabs; any navigation closes it.
    public internal(set) var externalFile: ExternalFileCard? { didSet { externalReads.request &+= 1 } }
    /// The files from outside being read (``showExternalFile(_:)``) and the navigations they wait for.
    var externalReads = ExternalFileReads()
    /// The view (table, kanban, calendar; docs/18) shown in the middle column instead of the note.
    public internal(set) var openView: ViewPanelModel?
    /// The saved views of the vault (`.note62/views`), by name.
    public internal(set) var savedViews: [SavedViewItem] = []
    /// Counts the finished reads of `.note62/views`, also when a view changed but not the list (previews refresh).
    public internal(set) var savedViewsRevision = 0
    /// The CSS snippets of the vault with their switches (docs/14); see `VaultSession+Snippets`.
    public internal(set) var snippetStates: [CSSSnippets.State] = []
    /// The CSS of the snippets that are on and apply, in file name order.
    public internal(set) var snippetCSS = ""
    /// Grows when ``snippetCSS`` changed, so the previews apply it.
    public internal(set) var snippetRevision = 0
    @ObservationIgnored let snippetsWatch = SavedViewsWatch()
    /// Counts the batches of changes that touched a diagram file (or may have): a note that embeds one reads it again.
    public internal(set) var diagramRevision = 0
    /// Why an attachment could not be stored (the app shows it once and clears it).
    public var attachmentFailure: AttachmentFailure?
    /// The new Inbox note that took a photo or a scan whose note was closed (the app says so once and clears it).
    public var capturedElsewhere: String?
    /// How links to new attachments are written (a setting of the vault).
    public var attachmentLinkStyle: AttachmentLinkStyle = .wikilink
    /// The settings of the vault (`.note62/settings.json`): daily notes and templates.
    public internal(set) var settings = VaultSettings()
    /// The settings as `settings.json` has them, before the role Journal decides the daily folder.
    var loadedSettings = VaultSettings()
    /// How many times this window has saved `settings.json`: a read of the watch that started before a save is stale.
    @ObservationIgnored var settingsSaves = 0
    /// False when the role Journal is "Don't use": the daily notes are off (no ribbon icon, menu items, commands).
    public internal(set) var dailyNotesEnabled = true
    /// What the window shows when the vault is opened and when its last tab is closed (``VaultSession/homePage``).
    public internal(set) var homePage = HomePage.none
    /// The lock keys of the vault and the unlocked state of its locked notes (docs/16).
    public let locks: VaultLockModel
    /// The folders marked as locked (docs/16): notes created in or moved into them are locked right away.
    public internal(set) var lockedFolders: Set<String> = []
    /// What the marks of the protected folders said last, and whether some could not be read.
    var protection = ProtectionReading()
    /// Why something was not written that has no place of its own to say so (the app shows it once and clears it).
    public var writeRefusal: String?
    /// Notes moved into a locked folder that could not be locked (plain files); the app tells the user and clears it.
    public var unprotectedMovedNotes: [String] = []
    /// Folders that were renamed or moved and whose protection mark could not be written at the new place.
    public var unmarkedFolders: [String] = []
    /// The synchronization of the vault (docs/06); `nil` when the app has none (tests, tools).
    public let sync: SyncService?
    /// This session uses ``sync`` (several windows of a vault share it; it stops with the last one).
    @ObservationIgnored private var syncAttached = false
    /// How the tree is ordered: folders always first, then by name (docs/09).
    public var sortOrder = TreeSortOrder.nameAscending {
        didSet { if sortOrder != oldValue { rebuildRows() } }
    }
    /// The `attachments` folders are hidden in the tree unless this is on (docs/05); kept per vault in `preferences`.
    public var showsAttachmentFolders = false {
        didSet { if showsAttachmentFolders != oldValue { attachmentFoldersDidChange() } }
    }
    @ObservationIgnored let preferences: UserDefaults?
    public internal(set) var note: NoteState = .none { didSet { noteDidChange(from: oldValue) } }
    /// The note in the editor (text, saving, conflicts); `nil` while no note is loaded.
    public internal(set) var openNote: OpenNote?
    /// Counts the notes opened by the person (a click, a link, a tab, a history step, a view that gave way to a
    /// note); a rename, move, lock or unlock and a read again do not count (Settings › General follows it).
    public internal(set) var noteOpenCount = 0
    /// Counts every time the middle column is asked to show something, also what it shows already: a layer over it
    /// (the detail of a habit on the iPad) closes then.
    public internal(set) var placeShownCount = 0
    /// Notes that were closed in the editor while their last write failed: they keep trying to save (the text is
    /// not lost) until it is written; quitting and `saveOpenNote()` write them too.
    @ObservationIgnored var unsavedClosedNotes: [OpenNote] = []
    /// Old paths of an in-app rename or move in progress: their notes vanish from the disk but their tabs follow them.
    @ObservationIgnored var pathsInRefactor: [String] = []
    /// A note was locked by the app: the next removal from the index has to be scrubbed (docs/16).
    @ObservationIgnored var scrubWanted = false
    @ObservationIgnored var scrubRunning = false
    @ObservationIgnored var scrubPending = false
    /// How many scrubs of the index ran (tests).
    @ObservationIgnored var scrubCount = 0
    /// True until the first scan is done.
    public private(set) var isLoading = true
    /// Set when the vault could not be scanned (the folder was moved away, ...).
    public internal(set) var scanFailure: String?
    /// True when the file system watcher could not start; the tree then updates only on ``reload()``.
    public private(set) var watcherFailed = false
    /// The search index (`nil` until it is open). Reading it never blocks the main thread.
    public internal(set) var index: VaultIndex?
    public internal(set) var indexState: IndexState = .disabled
    /// Grows whenever the index changed (a note was indexed or removed), so views can search again.
    public internal(set) var indexRevision = 0 { didSet { indexDidChange() } }
    /// How many tasks the fixed views of the sidebar hold (zero until the index is ready).
    public internal(set) var taskCounts = TaskViewCounts()
    /// Why the task counts could not be read from the index (nil while they can); the counts keep their last value.
    public internal(set) var taskCountsFailure: String?
    /// The look back of the done view that the "Done" number counts (what the view shows, 7 or 30 days).
    public internal(set) var taskDoneDays = TaskViewModel.defaultDoneDays
    public internal(set) var taskTags: [TaskTagCount] = []
    /// The view of tasks shown in the middle column instead of a note; `nil` shows the note.
    public internal(set) var taskView: TaskViewModel?
    /// Grows whenever "today" may have become another day (midnight, a new time zone, a changed clock), so views
    /// that show the tasks relative to today can evaluate them again.
    public internal(set) var dayRevision = 0
    /// Vault paths of the notes opened last, the newest first.
    public internal(set) var recentPaths: [String]
    /// The tabs of the window; each has its own history. No tab until a note is opened.
    public internal(set) var tabs: [NoteTab] = []
    public internal(set) var activeTabID: UUID?
    let workspaceStore: (any WorkspaceStore)?
    /// False until the saved workspace was restored, so that the empty start state never overwrites it.
    @ObservationIgnored var workspaceReady = false

    private let backend: VaultWatchBackend
    let autosaveDelay: Duration
    let indexLocation: IndexLocation
    /// Which folders the excluded paths meant (`reconcileExcludedFolders`).
    @ObservationIgnored let excludedMemory: ExcludedFolderMemory?
    let recentsStore: (any NoteRecentsStore)?
    /// The folder of the version history (``HistoryMoves``); `nil`: moved notes keep their versions where they are.
    let versionHistoryDirectory: URL?
    @ObservationIgnored var versionHistoryMove: Task<Void, Never>?  // the last move handed over; the next waits
    /// When the trash was emptied last; without it the trash is never emptied by the session (tests, tools).
    let trashSweepStore: (any TrashSweepStore)?
    /// The notice about Git and synchronization (docs/06); it never appears without a store.
    public let gitSyncNotice: GitSyncNotice
    @ObservationIgnored private var watcher: (any VaultWatcher)?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    /// Called when the watcher sees that the folder of the vault is gone or moved away.
    @ObservationIgnored var rootDidDisappear: (@MainActor () -> Void)?
    @ObservationIgnored let savedViewsWatch = SavedViewsWatch()
    @ObservationIgnored let folderRolesWatch = SavedViewsWatch()
    @ObservationIgnored var noteTask: Task<Void, Never>?
    /// Opens the home page when the vault was opened (``VaultSession/openHomePageOnStart()``).
    @ObservationIgnored var homeStartTask: Task<Void, Never>?
    /// How the window is filled when the vault is opened; set before ``start()``.
    @ObservationIgnored var startMode = VaultStart.byHand
    /// Whether the window opens the home page when the vault is opened and closes the tab of a note that vanished
    /// from the disk: the window of the Mac does; the phone follows a deleted note with its own navigation.
    @ObservationIgnored var managesTabs = VaultSession.platformManagesTabs
    @ObservationIgnored private var started = false
    /// ``stop()`` ran; a ``start()`` still scanning must not arm anything.
    @ObservationIgnored private var stopped = false
    /// The session was stopped (the window closed, the vault closed); windows that hold it let go of it.
    public private(set) var isStopped = false
    /// Observers that refresh the task counts when the day changes.
    @ObservationIgnored var dayObservers: [any NSObjectProtocol] = []
    /// Wakes the session at the next moment a task due today with a time becomes overdue.
    @ObservationIgnored var overdueTimer: Task<Void, Never>?
    /// Where the day-change notifications arrive (the system's center; a test gives each session its own).
    @ObservationIgnored let dayNotifications: NotificationCenter
    @ObservationIgnored var indexTask: Task<Void, Never>?
    @ObservationIgnored var indexFollowTask: Task<Void, Never>?
    /// Watcher batches for the indexer, processed one after another.
    @ObservationIgnored var indexEvents: AsyncStream<[VaultChange]>.Continuation?
    /// Subscribers to the watcher events (`changes()`).
    @ObservationIgnored var changeObservers: [UUID: AsyncStream<[VaultChange]>.Continuation] = [:]
    @ObservationIgnored let observers = ProtectionObservers()
    let enrichmentJob = EnrichmentJob()
    /// The indexer of the open index (renames tell it about their moves).
    @ObservationIgnored var indexer: VaultIndexer?
    /// What the links of the editors are resolved with, built from the tree and the index on demand.
    @ObservationIgnored var linkIndexCache: NoteLinkIndex?
    @ObservationIgnored var suggestionNamesCache: LinkSuggestionNames?
    /// Notes of the index (titles and aliases), for links by alias and for the suggestions.
    @ObservationIgnored var indexedNotes: [IndexedNote] = []
    /// Folded alias to the notes that have it.
    @ObservationIgnored var linkAliases: [String: [String]] = [:]
    /// The aliases as they are written, for the links of the preview.
    @ObservationIgnored var linkAliasNames: Set<String> = []
    /// The tags of the index with their counts, for the suggestions after `#`.
    @ObservationIgnored var editorTags: [EditorTag] = []
    @ObservationIgnored var badgeUses: [BadgeUse] = [] { didSet { badgeRanking = nil } }
    @ObservationIgnored var badgeRanking: BadgeRanking?
    /// The title of the "create note" suggestion; the app sets a localized one.
    @ObservationIgnored public var createNoteSuggestionTitle: @MainActor (String) -> String = { "Create “\($0)”" }
    /// The words the ```` ```tasks ```` and ```` ```view ```` blocks of the preview show; the app sets localized ones.
    @ObservationIgnored public var taskTexts = TaskTexts()
    @ObservationIgnored public var viewBlockTexts = ViewBlockTexts()
    @ObservationIgnored public var tagOpener: (@MainActor (String) -> Void)?  // the notes with a tag
    /// Opens an attachment that a link points to (preview or the system), and the file picker of "Attachment…".
    @ObservationIgnored public var attachmentOpener: (@MainActor (String) -> Void)?
    /// A picture that was tapped in the preview; the app opens it when it is a drawing (``drawingToEdit(at:)``).
    @ObservationIgnored public var drawingOpener: (@MainActor (String, Int?) -> Void)?
    /// Opens the canvas for New Drawing of the menu of New Note.
    @ObservationIgnored public var newDrawingOpener: (@MainActor (NewDrawingPlace) -> Void)?
    /// The drawings on a canvas, by their draft: each keeps itself when the vault is closed (``OpenDrawing``).
    @ObservationIgnored var openDrawings: [UUID: @MainActor () -> Void] = [:]
    /// Forms that hold typed text of the open note outside its editor (``NotePropertiesModel/follow(_:)``).
    @ObservationIgnored let pendingForms = NSHashTable<NotePropertiesModel>.weakObjects()
    /// Fields outside the editor with something typed; held here, their views may be gone when it is written.
    @ObservationIgnored var fieldEdits: [FieldEdit] = []
    /// Set by the preview: a drawing was written over under the same name, so the page must read it again.
    @ObservationIgnored var drawingOverwritten: (@MainActor () -> Void)?
    @ObservationIgnored public var attachmentPicker: (@MainActor (String) -> Void)?
    @ObservationIgnored public var abilities = PlatformAbilities.current
    /// The moves of the same step that came before ``lastRefactor`` (a move of several items); ⌘Z takes them back after it.
    public internal(set) var earlierRefactors: [RefactorOutcome] = []
    /// The last rename or move, which ⌘Z takes back as long as nothing was edited after it.
    public internal(set) var lastRefactor: RefactorOutcome? {
        // One way back at a time: a rename or a move replaces the offer to take the last trash back.
        didSet { if lastRefactor != nil { offerUndoOfRefactor() } }
    }
    /// Pinned notes, the last note put into the trash and the last paths that changed (``VaultSession/pinnedNotes``).
    let items = ItemTracking()
    /// The favorite notes (docs/09, ``VaultSession/favoritePaths``).
    @ObservationIgnored lazy var favorites = FavoritesHub.shared(for: vault)
    /// A line to show once the note at `path` is in the editor.
    @ObservationIgnored var pendingReveal: (path: String, line: NoteLine)?
    @ObservationIgnored let openRequests = OpenRequests()
    /// A section of the sidebar the window is asked to show (a button of the menu bar window); the window clears it.
    public var requestedListSection: MenuWindow.ListSection?
    /// The views that were opened from a definition and are not saved yet, by the id of their tab entry.
    @ObservationIgnored var draftViews: [UUID: ViewPanelModel] = [:]
    /// The drafts made by `openFixedView`, so that a second click shows the open one.
    @ObservationIgnored var fixedViewDrafts: [UUID: NewViewKind] = [:]
    /// Keeps security-scoped access to the vault folder open as long as the session lives.
    @ObservationIgnored let scope: SecurityScope?
    /// The clock of attachment names (tests set it).
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    public init(
        vault: Vault, scope: SecurityScope? = nil, watcherBackend: VaultWatchBackend = .automatic,
        autosaveDelay: Duration = .seconds(1), indexLocation: IndexLocation = .none,
        recentsStore: (any NoteRecentsStore)? = nil, workspaceStore: (any WorkspaceStore)? = nil,
        trashSweepStore: (any TrashSweepStore)? = nil, gitSyncNoticeStore: (any GitSyncNoticeStore)? = nil,
        lockServices: LockServices = LockServices(),
        sync: SyncServices? = nil, versionHistoryDirectory: URL? = nil,
        dayNotifications: NotificationCenter = .default, preferences: UserDefaults? = nil
    ) {
        self.vault = vault
        self.preferences = preferences
        self.showsAttachmentFolders = Self.storedShowsAttachmentFolders(preferences, vault: vault.id)
        self.dayNotifications = dayNotifications
        self.sync = sync.map { SyncService.shared(vault: vault, services: $0) }
        self.locks = VaultLockModel(vaultRoot: vault.rootURL, services: lockServices)
        self.workspaceStore = workspaceStore
        self.scope = scope
        self.backend = watcherBackend
        self.autosaveDelay = autosaveDelay
        self.indexLocation = indexLocation
        excludedMemory = Self.excludedFolderMemory(for: vault, index: indexLocation)
        self.recentsStore = recentsStore
        self.versionHistoryDirectory = versionHistoryDirectory
        self.trashSweepStore = trashSweepStore
        self.gitSyncNotice = GitSyncNotice(vault: vault.id, root: vault.rootURL, store: gitSyncNoticeStore)
        self.recentPaths = recentsStore?.load(vault: vault.id) ?? []
        self.root = .emptyRoot(name: vault.name)
        followLocks()
        keepVersionsWhenSaving()
        registerAsLive()
    }

    // MARK: - Life cycle

    /// Arms the watcher, then scans the vault (in this order, so no change is missed) and starts processing
    /// watcher events. Returns after the first scan.
    public func start() async {
        guard !started, !stopped else { return }
        started = true
        let loaded = VaultSettings.load(from: vault)
        vault.adoptJournalRole(from: loaded)
        applyFolderRoles(to: loaded)
        homePage = vault.loadHomePage()
        observeAttachmentFolders()
        var stream: AsyncStream<[VaultChange]>?
        let watcher = vault.makeWatcher(backend: backend)
        do {
            // Off the main actor: a polling watcher takes its first snapshot of the whole vault while it starts.
            stream = try await OffMain.job { try watcher.startStream() }.value
            self.watcher = watcher
        } catch {
            watcherFailed = true
        }
        // Closed while the watcher was starting: `stop()` did not know about it yet.
        guard !stopped else {
            watcher.stop()
            self.watcher = nil
            return
        }
        observers.folderSaves = observeExcludedFolderSaves()
        await reconcileExcludedFolders(nil)
        await reloadAfterRecovery()
        guard !stopped else { return }  // closed during the scan: nothing may be attached now
        if scanFailure == nil {
            await showNotesAtStart()
            guard !stopped else { return }
        }
        isLoading = false
        startIndexing()
        startTrashSweep()
        startSavedViewsWatch()
        startSnippetsWatch()
        await refreshFavorites()
        guard !stopped else { return }
        startFolderRolesWatch()
        syncAttached = sync != nil
        sync?.attach()
        if let stream {
            watchTask = Task { [weak self] in
                // A burst from outside (`git pull`, `checkout`, `rebase`) arrives as one batch, not as hundreds.
                for await batch in stream.settled() {
                    guard let self else { return }
                    await self.handle(batch)
                }
            }
        }
    }

    /// Stops the watcher and cancels pending reads; unsaved changes of the open note are written first. The
    /// session is not usable afterwards.
    public func stop() {
        // First of all: what is typed beside the note goes into it while it is still open.
        commitPendingForms()
        stopped = true
        isStopped = true
        homeStartTask?.cancel()
        recordCaret()
        persistWorkspace()
        // Before the note is closed and the notes are locked: what protects a drawing is judged as it was drawn.
        for keep in openDrawings.values { keep() }
        closeEntryDrafts()
        openNote?.close(finally: true)
        for kept in unsavedClosedNotes { kept.close(finally: true) }
        unsavedClosedNotes = []
        lockNotesOfClosingWindow()
        if syncAttached { sync?.detach() }
        syncAttached = false
        watchTask?.cancel()
        watchTask = nil
        noteTask?.cancel()
        noteTask = nil
        watcher?.stop()
        watcher = nil
        indexTask?.cancel()
        indexTask = nil
        indexFollowTask?.cancel()
        indexFollowTask = nil
        stopIndexWork()
        items.sweepTask?.cancel()
        items.sweepTask = nil
        indexEvents?.finish()
        indexEvents = nil
        finishChangeObservers()
        stopPeriodicWatches()
    }

    // MARK: - Tree state

    func setRoot(_ newRoot: TreeItem) {
        guard newRoot != root else { return }
        linkIndexCache = nil  // first: the observers of the root resolve names
        root = newRoot
        linkRevision += 1
        suggestionNamesCache = nil
        rebuildRows()
        openNote?.editor.linkStatesDidChange()
    }

    func rebuildRows() {
        var result: [TreeRow] = []
        let hidden = { (item: TreeItem) in
            item.isHiddenFolder
                || (!self.showsAttachmentFolders && item.isFolder
                    && VaultPath.folded(item.name) == AttachmentNaming.folderName)
        }
        func append(_ items: [TreeItem], depth: Int) {
            for item in items where !hidden(item) {
                let isExpanded = item.isFolder && expanded.contains(item.id)
                let expandable = item.isFolder && item.children.contains { !hidden($0) }
                result.append(TreeRow(item: item, depth: depth, isExpanded: isExpanded, isExpandable: expandable))
                if isExpanded { append(sortOrder.apply(to: item.children), depth: depth + 1) }
            }
        }
        append(sortOrder.apply(to: root.children), depth: 0)
        rows = result
    }

    public func isExpanded(_ path: String) -> Bool { expanded.contains(path) }

    public func setExpanded(_ path: String, _ value: Bool) {
        guard let item = root.item(at: path), item.isFolder, !path.isEmpty else { return }
        if value { expanded.insert(path) } else { expanded.remove(path) }
        rebuildRows()
        persistWorkspace()
    }

    // MARK: - Selection and the open note

    /// Selects an item in the sidebar. A note is opened, an attachment with a preview is shown instead of the
    /// note; selecting a folder keeps what is open.
    public func select(_ path: String?) {
        if let path, openInViewer(path) { return }
        selection = path
        items.treeSelection = TreeSelection(single: path)
        guard let path, let item = root.item(at: path) else { return }
        switch item.kind {
        case .note: navigate(to: path)
        case .attachment where item.opensInEditor: navigate(to: path)
        case .attachment:
            if item.attachmentKind.hasPreview {
                dropExternalFile(because: "an attachment selected")
                openView = nil
                openAttachmentPath = path
                placeShownCount += 1
            }
        case .folder: break
        }
    }

    /// Expands all folders above `path`.
    func expandAncestors(of path: String) {
        var parent = VaultPath.parent(of: path)
        while !parent.isEmpty {
            expanded.insert(parent)
            parent = VaultPath.parent(of: parent)
        }
        rebuildRows()
    }

    /// Expands all folders above `path` and selects it (used by the breadcrumb and by reopening a note).
    public func reveal(_ path: String) {
        expandAncestors(of: path)
        select(path)
    }

    /// Opens a folder in the sidebar: expands it and the folders above it and selects it.
    public func revealFolder(_ path: String) {
        guard root.item(at: path)?.isFolder == true else { return }
        expanded.insert(path)
        reveal(path)
    }

    /// Writes the unsaved changes of the open note now (the app is quitting, the window closes).
    public func saveOpenNote() {
        openNote?.flushNow()
        for kept in unsavedClosedNotes { kept.flushNow() }
        unsavedClosedNotes.removeAll { !$0.isDirty }
        recordCaret()
        persistWorkspace()
    }

    /// Shows the note `path` (a line, when given, is selected once the note is in the editor).
    /// - Parameter continuing: the same note under a new path (locked or unlocked): not a note newly opened.
    func startOpening(_ path: String, line: NoteLine? = nil, continuing: Bool = false) {
        guard !isHeldByMove(path) else { return }
        if !continuing { placeShownCount += 1 }
        if !continuing, note.path.map(VaultPath.normalized) != VaultPath.normalized(path) { countNewlyOpened() }
        if !continuing { settleParkedEditorRequest(opening: path) }
        dropExternalFile(because: "a note opened")
        openAttachmentPath = nil
        // A view covers the note: what is typed in its fields is written before it goes.
        if taskView != nil || openView != nil { commitPendingForms() }
        taskView = nil
        openView = nil
        if let line { pendingReveal = line.rawValue > 0 ? (path, line) : nil }
        noteOpened(path)
        if note.path == path, case .loaded = note {
            applyPendingReveal(path)
            return
        }
        commitPendingForms()
        closeOpenNote()
        note = .loading(path: path)
        loadNote(path)
    }

    func closeOpenNote() {
        unsavedClosedNotes.removeAll { !$0.isDirty }
        if let closing = openNote, !closing.close() { unsavedClosedNotes.append(closing) }
        openNote = nil
    }

    // MARK: - Watcher events

    func handle(_ batch: [VaultChange]) async {
        // The folder of the vault was deleted or moved (to the Trash): nothing more is read or written here.
        if let rootDidDisappear, (try? vault.verifyRoot()) == nil {
            rootDidDisappear()
            return
        }
        await reconcileExcludedFolders(batch)
        indexEvents?.yield(batch)
        broadcast(batch)
        if batch.contains(where: Self.mayTouchDiagram) { diagramRevision += 1 }
        sync?.vaultDidChange(batch)
        let vault = vault
        let current = root
        let (outcome, journals) = await OffMain.job {
            // A folder that moved or went to the trash took its role along, and `vault.json` may have changed.
            vault.refreshFolderRoles()
            return (Self.refresh(vault: vault, root: current, batch: batch), JournalStore(vault: vault).marks())
        }.value
        guard !Task.isCancelled else { return }
        applyFolderRoles(to: loadedSettings)
        followJournals(journals)
        switch outcome.result {
        case .success(let tree):
            scanFailure = nil
            setRoot(tree)
        case .failure(let message):
            scanFailure = message
        }
        let kept = openNoteMissingFromTreeButOnDisk()
        if let open = note.path {
            // The open note disappeared or its content may have changed.
            if root.item(at: open) == nil, note.path == open, kept == nil {
                noteTask?.cancel()
                note = .failed(path: open, .notFound)
                noteBecameUnreadable(open)
                closeTabsOfVanishedNote(open)
            } else if outcome.affects(open) {
                loadNote(open)
            }
        }
        pruneSelection(keeping: kept)
        refreshOpenAttachment(after: outcome)
    }
}
