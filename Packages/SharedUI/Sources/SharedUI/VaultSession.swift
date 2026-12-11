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

/// Why a note cannot be shown.
public enum NoteFailure: Error, Equatable, Sendable {
    case notFound
    case notUTF8
    case symbolicLink
    /// The file is bigger than VaultKit reads (`VaultError.fileTooLarge`).
    case tooLarge
    case other(String)

    init(_ error: Error) {
        switch error as? VaultError {
        case .notFound?: self = .notFound
        case .notUTF8?: self = .notUTF8
        case .symbolicLink?: self = .symbolicLink
        case .fileTooLarge?: self = .tooLarge
        default: self = .other((error as NSError).localizedDescription)
        }
    }

    /// The system description of the failure (the app shows its own localized text for the known cases).
    var message: String {
        switch self {
        case .other(let message): message
        default: String(describing: self)
        }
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
    case directory(URL)
}

/// What the index of the open vault is doing.
public enum IndexState: Equatable, Sendable {
    case disabled
    /// Opening the database and comparing it with the files (the first run on a big vault takes a while).
    case building
    case ready
    case failed(String)
}

/// State of one open vault window: the folder tree, expansion, selection and the open note. Disk access
/// (scanning, reading) runs off the main thread, the watcher keeps the tree current.
@MainActor
@Observable
public final class VaultSession {
    public let vault: Vault
    /// The whole tree (root is `""`); the root itself is not shown.
    public private(set) var root: TreeItem
    /// Visible rows of the tree, derived from ``root`` and ``expanded``.
    public private(set) var rows: [TreeRow] = []
    public internal(set) var expanded: Set<String> = []
    /// Selected sidebar item (a folder or a note).
    public internal(set) var selection: String?
    /// The attachment (an image or a PDF) shown in the middle column instead of the note; `nil` shows the note.
    public internal(set) var openAttachmentPath: String?
    /// The view (table, kanban, calendar; docs/18) shown in the middle column instead of the note.
    public internal(set) var openView: ViewPanelModel?
    /// The saved views of the vault (`.note62/views`), by name.
    public internal(set) var savedViews: [SavedViewItem] = []
    /// Why an attachment could not be stored (the app shows it once and clears it).
    public var attachmentFailure: AttachmentFailure?
    /// How links to new attachments are written (a setting of the vault).
    public var attachmentLinkStyle: AttachmentLinkStyle = .wikilink
    /// The settings of the vault (`.note62/settings.json`): daily notes and templates.
    public internal(set) var settings = VaultSettings()
    /// The lock keys of the vault and the unlocked state of its locked notes (docs/16).
    public let locks: VaultLockModel
    /// The `attachments` folders are hidden in the tree unless this is on (docs/05).
    public var showsAttachmentFolders = false {
        didSet { if showsAttachmentFolders != oldValue { rebuildRows() } }
    }
    public internal(set) var note: NoteState = .none
    /// The note in the editor (text, saving, conflicts); `nil` while no note is loaded.
    public internal(set) var openNote: OpenNote?
    /// Notes that were closed in the editor while their last write failed: they keep trying to save (the text is
    /// not lost) until it is written; quitting and `saveOpenNote()` write them too.
    @ObservationIgnored var unsavedClosedNotes: [OpenNote] = []
    /// Notes that are being locked right now (normalized paths): they cannot be opened, so no editor writes the
    /// plain file again while it is replaced by the locked one.
    @ObservationIgnored var pathsBeingLocked: Set<String> = []
    /// A note was locked by the app: the next removal from the index has to be scrubbed (docs/16).
    @ObservationIgnored var scrubWanted = false
    @ObservationIgnored var scrubRunning = false
    @ObservationIgnored var scrubPending = false
    /// How many scrubs of the index ran (tests).
    @ObservationIgnored var scrubCount = 0
    /// True until the first scan is done.
    public private(set) var isLoading = true
    /// Set when the vault could not be scanned (the folder was moved away, ...).
    public private(set) var scanFailure: String?
    /// True when the file system watcher could not start; the tree then updates only on ``reload()``.
    public private(set) var watcherFailed = false
    /// The search index (`nil` until it is open). Reading it never blocks the main thread.
    public internal(set) var index: VaultIndex?
    public internal(set) var indexState: IndexState = .disabled
    /// Grows whenever the index changed (a note was indexed or removed), so views can search again.
    public internal(set) var indexRevision = 0 {
        didSet { indexDidChange() }
    }
    /// How many tasks the fixed views of the sidebar hold (zero until the index is ready).
    public internal(set) var taskCounts = TaskViewCounts()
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
    private let autosaveDelay: Duration
    let indexLocation: IndexLocation
    let recentsStore: (any NoteRecentsStore)?
    @ObservationIgnored private var watcher: (any VaultWatcher)?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored let savedViewsWatch = SavedViewsWatch()
    @ObservationIgnored var noteTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// Observers that refresh the task counts when the day changes.
    @ObservationIgnored var dayObservers: [any NSObjectProtocol] = []
    @ObservationIgnored var indexTask: Task<Void, Never>?
    @ObservationIgnored var indexFollowTask: Task<Void, Never>?
    /// Watcher batches for the indexer, processed one after another.
    @ObservationIgnored var indexEvents: AsyncStream<[VaultChange]>.Continuation?
    /// The indexer of the open index (renames tell it about their moves).
    @ObservationIgnored var indexer: VaultIndexer?
    /// What the links of the editors are resolved with, built from the tree and the index on demand.
    @ObservationIgnored var linkIndexCache: NoteLinkIndex?
    @ObservationIgnored var linkCandidatesCache: [QuickOpenCandidate]?
    /// Notes of the index (titles and aliases), for links by alias and for the suggestions.
    @ObservationIgnored var indexedNotes: [IndexedNote] = []
    /// Folded alias to the notes that have it.
    @ObservationIgnored var linkAliases: [String: [String]] = [:]
    /// The title of the "create note" suggestion; the app sets a localized one.
    @ObservationIgnored public var createNoteSuggestionTitle: @MainActor (String) -> String = { "Create “\($0)”" }
    /// The words the ```` ```tasks ```` blocks of the preview show themselves; the app sets localized ones.
    @ObservationIgnored public var taskTexts = TaskTexts()
    /// The words the ```` ```view ```` blocks of the preview show themselves; the app sets localized ones.
    @ObservationIgnored public var viewBlockTexts = ViewBlockTexts()
    /// Opens an attachment that a link points to (the app knows how: preview or the system).
    @ObservationIgnored public var attachmentOpener: (@MainActor (String) -> Void)?
    /// The last rename or move, which ⌘Z takes back as long as nothing was edited after it.
    public internal(set) var lastRefactor: RefactorOutcome?
    /// A line to show once the note at `path` is in the editor.
    @ObservationIgnored var pendingReveal: (path: String, line: Int)?
    /// Keeps security-scoped access to the vault folder open as long as the session lives.
    @ObservationIgnored private let scope: SecurityScope?
    /// The clock of attachment names (tests set it).
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    public init(
        vault: Vault, scope: SecurityScope? = nil, watcherBackend: VaultWatchBackend = .automatic,
        autosaveDelay: Duration = .seconds(1), indexLocation: IndexLocation = .none,
        recentsStore: (any NoteRecentsStore)? = nil, workspaceStore: (any WorkspaceStore)? = nil,
        lockServices: LockServices = LockServices()
    ) {
        self.vault = vault
        self.locks = VaultLockModel(vaultRoot: vault.rootURL, services: lockServices)
        self.workspaceStore = workspaceStore
        self.scope = scope
        self.backend = watcherBackend
        self.autosaveDelay = autosaveDelay
        self.indexLocation = indexLocation
        self.recentsStore = recentsStore
        self.recentPaths = recentsStore?.load(vault: vault.id) ?? []
        self.root = .emptyRoot(name: vault.name)
        locks.willLock = { [weak self] in self?.prepareToLock() ?? true }
        locks.didUnlock = { [weak self] in self?.notesDidUnlock() }
    }

    // MARK: - Life cycle

    /// Arms the watcher, then scans the vault (in this order, so no change is missed) and starts processing
    /// watcher events. Returns after the first scan.
    public func start() async {
        guard !started else { return }
        started = true
        settings = VaultSettings.load(from: vault)
        var stream: AsyncStream<[VaultChange]>?
        let watcher = vault.makeWatcher(backend: backend)
        do {
            stream = try watcher.startStream()
            self.watcher = watcher
        } catch {
            watcherFailed = true
        }
        await reload()
        if scanFailure == nil { restoreWorkspace() }
        isLoading = false
        startIndexing()
        startSavedViewsWatch()
        if let stream {
            watchTask = Task { [weak self] in
                for await batch in stream {
                    guard let self else { return }
                    await self.handle(batch)
                }
            }
        }
    }

    /// Stops the watcher and cancels pending reads; unsaved changes of the open note are written first. The
    /// session is not usable afterwards.
    public func stop() {
        recordCaret()
        persistWorkspace()
        openNote?.close()
        for kept in unsavedClosedNotes { kept.close() }
        unsavedClosedNotes = []
        locks.lock()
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
        indexEvents?.finish()
        indexEvents = nil
        stopPeriodicWatches()
    }

    /// Rescans the whole vault.
    public func reload() async {
        let vault = vault
        let result = await Task.detached(priority: .userInitiated) { Self.scanAll(vault) }.value
        switch result {
        case .success(let tree):
            scanFailure = nil
            setRoot(tree)
        case .failure(let message):
            scanFailure = message
        }
    }

    // MARK: - Tree state

    func setRoot(_ newRoot: TreeItem) {
        guard newRoot != root else { return }
        root = newRoot
        linkIndexCache = nil
        linkCandidatesCache = nil
        rebuildRows()
        openNote?.editor.linkStatesDidChange()
    }

    func rebuildRows() {
        var result: [TreeRow] = []
        let hidden = { (item: TreeItem) in
            !self.showsAttachmentFolders && item.isFolder && VaultPath.folded(item.name) == AttachmentNaming.folderName
        }
        func append(_ items: [TreeItem], depth: Int) {
            for item in items where !hidden(item) {
                let isExpanded = item.isFolder && expanded.contains(item.id)
                let expandable = item.isFolder && item.children.contains { !hidden($0) }
                result.append(TreeRow(item: item, depth: depth, isExpanded: isExpanded, isExpandable: expandable))
                if isExpanded { append(item.children, depth: depth + 1) }
            }
        }
        append(root.children, depth: 0)
        rows = result
    }

    public func isExpanded(_ path: String) -> Bool { expanded.contains(path) }

    public func setExpanded(_ path: String, _ value: Bool) {
        guard let item = root.item(at: path), item.isFolder, !path.isEmpty else { return }
        if value { expanded.insert(path) } else { expanded.remove(path) }
        rebuildRows()
        persistWorkspace()
    }

    public func toggle(_ path: String) {
        setExpanded(path, !expanded.contains(path))
    }

    /// Right arrow: expands the selected folder.
    public func expandSelection() {
        guard let selection, root.item(at: selection)?.isFolder == true else { return }
        setExpanded(selection, true)
    }

    /// Left arrow: collapses the selected folder, or moves the selection to its parent folder.
    public func collapseSelection() {
        guard let selection else { return }
        if expanded.contains(selection) {
            setExpanded(selection, false)
        } else {
            let parent = VaultPath.parent(of: selection)
            if !parent.isEmpty { self.selection = parent }
        }
    }

    // MARK: - Selection and the open note

    /// Selects an item in the sidebar. A note is opened, an attachment with a preview is shown instead of the
    /// note; selecting a folder keeps what is open.
    public func select(_ path: String?) {
        selection = path
        guard let path, let item = root.item(at: path) else { return }
        switch item.kind {
        case .note: navigate(to: path)
        case .attachment:
            if item.attachmentKind.hasPreview {
                openView = nil
                openAttachmentPath = path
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

    /// Vault-relative path of the open note.
    public var openNotePath: String? { note.path }

    /// Folders above the open note and the note itself, for the breadcrumb: `(name, path)` pairs.
    public var breadcrumb: [(name: String, path: String)] {
        guard let path = openNotePath else { return [] }
        var result: [(String, String)] = []
        var current = ""
        for component in VaultPath.components(path) {
            current = VaultPath.join(current, component)
            result.append((component, current))
        }
        return result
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
    func startOpening(_ path: String, line: Int? = nil) {
        guard !pathsBeingLocked.contains(VaultPath.normalized(path)) else { return }
        openAttachmentPath = nil
        openView = nil
        if let line { pendingReveal = line > 0 ? (path, line) : nil }
        noteOpened(path)
        if note.path == path, case .loaded = note {
            applyPendingReveal(path)
            return
        }
        closeOpenNote()
        note = .loading(path: path)
        loadNote(path)
    }

    func closeOpenNote() {
        unsavedClosedNotes.removeAll { !$0.isDirty }
        if let closing = openNote, !closing.close() { unsavedClosedNotes.append(closing) }
        openNote = nil
    }

    /// A note that is not readable any more keeps its editor while it has unsaved changes (they must not be
    /// lost), otherwise the editor goes away.
    func noteBecameUnreadable(_ path: String) {
        if let current = openNote, current.path == path, current.isDirty { return }
        closeOpenNote()
    }

    /// Reads the note off the main thread. A read that finishes after another note was opened is dropped.
    func loadNote(_ path: String) {
        noteTask?.cancel()
        if isLockedPath(path) {
            loadLockedNote(path)
            return
        }
        let vault = vault
        noteTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<String, NoteFailure> in
                do { return .success(try vault.readNote(at: path)) } catch { return .failure(NoteFailure(error)) }
            }.value
            guard let self, !Task.isCancelled, self.note.path == path else { return }
            switch result {
            case .success(let text): self.present(text, at: path, writer: nil)
            case .failure(let failure):
                self.note = .failed(path: path, failure)
                self.pendingReveal = nil
                self.noteBecameUnreadable(path)
            }
        }
    }

    /// Shows the text of a note that was read (or decrypted) in the editor.
    func present(_ text: String, at path: String, writer: OpenNote.Writer?) {
        note = .loaded(path: path, text: text)
        if let current = openNote, current.path == path {
            current.diskDidChange(text)
        } else {
            closeOpenNote()
            let opened = OpenNote(
                vault: vault, path: path, text: text, autosaveDelay: autosaveDelay, writer: writer)
            openNote = opened
            // Attachments of a locked note would have to be encrypted too (docs/16): not yet, so none is stored.
            if !isLockedPath(path) { connectAttachments(of: opened) }
            connectLinks(of: opened)
        }
        applyPendingReveal(path)
    }

    // MARK: - Watcher events

    func handle(_ batch: [VaultChange]) async {
        indexEvents?.yield(batch)
        let vault = vault
        let current = root
        let outcome = await Task.detached(priority: .utility) {
            Self.refresh(vault: vault, root: current, batch: batch)
        }.value
        guard !Task.isCancelled else { return }
        switch outcome.result {
        case .success(let tree):
            scanFailure = nil
            setRoot(tree)
        case .failure(let message):
            scanFailure = message
        }
        if let open = note.path {
            // The open note disappeared or its content may have changed.
            if root.item(at: open) == nil, note.path == open {
                noteTask?.cancel()
                note = .failed(path: open, .notFound)
                noteBecameUnreadable(open)
            } else if outcome.affects(open) {
                loadNote(open)
            }
        }
        if let selected = selection, root.item(at: selected) == nil { selection = nil }
        if let shown = openAttachmentPath, root.item(at: shown) == nil { openAttachmentPath = nil }
    }

    // MARK: - Off-main work

    enum ScanResult: Sendable {
        case success(TreeItem)
        case failure(String)
    }

    struct Refresh: Sendable {
        var result: ScanResult
        /// `.changed` paths of the batch.
        var changedPaths: [String] = []
        /// Folders that were rescanned (`""` for the whole vault).
        var rescanned: [String] = []

        func affects(_ path: String) -> Bool {
            if changedPaths.contains(where: { VaultPath.normalized($0) == VaultPath.normalized(path) }) { return true }
            return rescanned.contains { VaultPath.isDescendant(path, of: $0) }
        }
    }

    nonisolated static func scanAll(_ vault: Vault) -> ScanResult {
        do {
            let tree = try vault.scan()
            guard let node = tree.root else {
                return .failure("The vault could not be scanned.")
            }
            return .success(TreeItem(node: node))
        } catch {
            return .failure((error as NSError).localizedDescription)
        }
    }

    /// Applies one batch of watcher changes to the tree. Rescans only the folders that really changed: a
    /// modified note that is already in the tree does not touch the tree at all.
    nonisolated static func refresh(vault: Vault, root: TreeItem, batch: [VaultChange]) -> Refresh {
        var full = false
        var folders = Set<String>()
        var changed: [String] = []
        var known: Set<String>?  // every file of the tree
        for change in batch {
            switch change {
            case .rescan:
                full = true
            case .subtreeChanged(let path):
                folders.insert(path)
            case .changed(let path):
                changed.append(path)
                let files = known ?? root.filePaths
                known = files
                if isFileOnDisk(vault, path) != files.contains(VaultPath.normalized(path)) {
                    folders.insert(VaultPath.parent(of: path))
                }
            }
        }
        if full || folders.contains("") {
            return Refresh(result: scanAll(vault), changedPaths: changed, rescanned: [""])
        }
        var tree = root
        var done: [String] = []
        for path in minimal(folders) {
            guard let updated = rescan(vault: vault, tree: tree, path: path) else {
                return Refresh(result: scanAll(vault), changedPaths: changed, rescanned: [""])
            }
            tree = updated
            done.append(path)
        }
        return Refresh(result: .success(tree), changedPaths: changed, rescanned: done)
    }

    /// Drops paths that lie below another path of the set.
    nonisolated static func minimal(_ folders: Set<String>) -> [String] {
        let sorted = folders.sorted { VaultPath.components($0).count < VaultPath.components($1).count }
        var kept: [String] = []
        for path in sorted where !kept.contains(where: { VaultPath.isDescendant(path, of: $0) }) {
            kept.append(path)
        }
        return kept
    }

    private nonisolated static func rescan(vault: Vault, tree: TreeItem, path: String) -> TreeItem? {
        guard let scanned = try? vault.scan(subtree: path) else { return nil }
        let replacement = scanned.root.map { TreeItem(node: $0) }
        return tree.replacing(path: path, with: replacement)
    }

    private nonisolated static func isFileOnDisk(_ vault: Vault, _ path: String) -> Bool {
        guard !VaultPath.name(of: path).hasPrefix("."), !vault.isExcluded(path, isDirectory: false) else {
            return false
        }
        var info = stat()
        let full = vault.rootURL.path + "/" + path
        return lstat(full, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }
}
