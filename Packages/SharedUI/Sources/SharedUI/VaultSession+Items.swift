import Foundation
import Observation
import VaultKit

// The trash of the vault with its undo, and the paths that changed (docs/09, "iPhone"). Renaming and
// moving are in `VaultSession+Refactor.swift`.

/// Paths that changed: notes and folders that moved (a rename is a move) or went away. The views that remember a
/// path (the tabs of the phone) follow them.
public struct PathChange: Equatable, Sendable {
    public struct Move: Equatable, Sendable {
        public let from: String
        public let to: String

        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }
    }

    /// Grows with every change, so a view sees that there is a new one even when the paths are the same.
    public var revision = 0
    public var moves: [Move] = []
    /// Items that are not in the vault any more (in the trash).
    public var removed: [String] = []

    public init(revision: Int = 0, moves: [Move] = [], removed: [String] = []) {
        self.revision = revision
        self.moves = moves
        self.removed = removed
    }

    /// Where the folder `path` is after this change: moved folders (and the ones below them) have new paths, and a
    /// folder that went to the trash (or lies in one) is replaced by the folder that held it.
    public func followed(folder path: String) -> String {
        var result = path
        for move in moves where VaultPath.isDescendant(result, of: move.from) {
            let rest = VaultPath.components(result).dropFirst(VaultPath.components(move.from).count)
            result = ([move.to] + rest).joined(separator: "/")
        }
        for gone in removed where !gone.isEmpty && VaultPath.isDescendant(result, of: gone) {
            result = VaultPath.parent(of: gone)
        }
        return result
    }
}

/// What the last move to the trash did, kept for the undo.
public struct TrashedItem: Sendable, Equatable {
    /// Where the item was.
    public let path: String
    /// Where it is now, under `.trash/`.
    public let trashPath: String
    public let isFolder: Bool
    /// The name as the tree showed it.
    public let name: String
    /// The folder roles (journal, inbox, ...) of the folders among the item, by the name of the role: the trash
    /// takes them away, the undo gives them back.
    let roles: [String: String]
    /// The other items that went to the trash in the same step (a selection of several): the undo takes them all back.
    var others: [TrashedItem] = []
    /// Which file went to the trash: a late undo must not take back another one that got its name there.
    var file: TrashedFile?

    /// How many items the step moved.
    public var itemCount: Int { 1 + others.count }
}

/// Why a note or a folder could not be trashed or taken back from the trash.
public enum ItemError: Error, Equatable, Sendable {
    case notFound(String)
    /// The item is, or holds, a locked note (or a locked folder) and the session is locked: unlock it first.
    case lockedNote
    /// The item is, holds or lies in a protected journal that is closed: open the journal first.
    case closedJournal
    /// The note is being encrypted right now (in this window or another one).
    case beingLocked
    /// The item is already on its way to the trash.
    case beingMoved
    /// The open note could not be written, so deleting it would lose what was typed.
    case unsavedChanges
    /// The open note has an unresolved conflict with the file on disk; settle it first.
    case unsavedConflict
    /// The name of a new folder is empty or has nothing that can be a file name.
    case invalidName
    /// Every numbered name of a new folder is taken.
    case alreadyExists(String)
    /// Something took the place of the item meanwhile; it stays in the trash.
    case restoreTargetExists(String)
    case other(String)
}

/// The state of ``VaultSession`` that the item management adds (`VaultSession.swift` has no room for more).
@MainActor
@Observable
final class ItemTracking {
    struct EntryBeingLeft {
        let path: String
        /// Ends when the entry is dealt with and no longer in ``entriesBeingLeft``.
        let task: Task<Void, Never>
    }

    /// A journal stayed open because its text could not be saved (``VaultSession/journalNotClosed``).
    var journalNotClosed = false
    /// ``VaultSession/noteIsOnScreen``.
    @ObservationIgnored var noteIsOnScreen = true
    /// Files that views over the window show now (``VaultSession/beginShowingFile(_:)``).
    @ObservationIgnored var shownFiles: [UUID: String] = [:]
    /// Entries that were left and may be removed as empty: until that is known, their journals stay open.
    @ObservationIgnored var entriesBeingLeft: [UUID: EntryBeingLeft] = [:]
    /// The closed journals whose content this window has dropped; a new one means that a mark arrived (a
    /// synchronization). `nil` while the notes are locked: nothing is shown then.
    @ObservationIgnored var closedJournals: Set<String>?
    /// The protected attachments whose content a view or a page took since it was dropped last, by their compared path.
    @ObservationIgnored var shownAttachments: Set<String> = []
    /// The notes lock because the window goes away, not because the person locked them.
    @ObservationIgnored var windowIsClosing = false
    /// Plans, applies and undos that hold the key of the locked notes right now: the locking of the notes waits for
    /// them, so that nothing decrypts or writes locked notes after the lock.
    @ObservationIgnored var lockedRefactorsRunning = 0
    /// The window went away or to the background while the key was held, so its notes could not lock: they lock as
    /// soon as the key is released (``VaultSession/lockNotesOfClosingWindow()``).
    @ObservationIgnored var lockWaitsForKey = false
    /// What the middle column shows since an item went to the trash, until the left panel was asked about it
    /// (``VaultSession/showingWhatIsLeft(_:)``).
    @ObservationIgnored var contentLeftByTrash: SidebarContentKey?
    var lastTrashed: TrashedItem?
    let undoBar = UndoBarVisibility()
    var pathChange = PathChange()
    /// ``VaultSession/folderIcon(atPath:)``.
    var specialFolders = SpecialFolders()
    /// ``VaultSession/unmarkedJournals``.
    var unmarkedJournals: [String] = []
    /// The entries that are being written in the pages of the journals (``VaultSession/journalDraft(in:)``).
    var journalDrafts: [JournalEntryDraft] = []
    /// The open sheets of New Entry (iPhone and iPad), and where what is typed in them is kept.
    @ObservationIgnored var entryDrafts: [OpenEntryDraft] = []
    @ObservationIgnored var entryDraftStore: JournalDraftStore?
    /// The selected items of the tree (``VaultSession/selectedPaths``).
    var treeSelection = TreeSelection()
    /// Items (normalized paths) that are being moved to the trash right now, in every window of the vault: nothing
    /// opens them and no second move starts until the first one is done.
    @ObservationIgnored var beingTrashed: Set<String> = []
    /// The emptying of the old items of the trash that runs after the vault was opened.
    @ObservationIgnored var sweepTask: Task<Void, Never>?
}

extension VaultSession {
    // MARK: - Paths that changed

    /// The paths of the moves were followed by the tabs, the selection and the pins.
    func recordPathChange(moves: [(from: String, to: String)] = [], removed: [String] = []) {
        guard !moves.isEmpty || !removed.isEmpty else { return }
        items.pathChange = PathChange(
            revision: items.pathChange.revision + 1, moves: moves.map { PathChange.Move(from: $0.from, to: $0.to) },
            removed: removed)
    }

    /// The last change of paths (a rename, a move, the trash).
    public var pathChange: PathChange { items.pathChange }

    // MARK: - Trash

    /// The last item that went to the trash, as long as the undo is offered.
    public var lastTrashed: TrashedItem? { items.lastTrashed }

    /// The bar that offers the undo is closed; the item stays in the trash of the vault (`.trash/`).
    public func dismissLastTrashed() {
        items.lastTrashed = nil
    }

    /// The undo is offered until the next rename, move or move to the trash, with no limit of time (the item stays in
    /// the trash); only its bar goes (``UndoBarVisibility``).
    func offerUndo(of trashed: TrashedItem) {
        items.lastTrashed = trashed
        // One way back at a time: the older rename or move is not offered again.
        dismissLastRefactor()
        items.undoBar.show()
    }

    /// How many notes lie in the folder `path` (at any depth); a note counts as one.
    public func noteCount(in path: String) -> Int {
        guard let item = root.item(at: path) else { return 0 }
        return item.isFolder ? item.noteCount : (item.kind == .note ? 1 : 0)
    }

    /// How many other files (images, PDFs, ...) lie in the folder `path`, at any depth.
    public func attachmentCount(in path: String) -> Int {
        func count(_ item: TreeItem) -> Int {
            item.children.reduce(0) { $0 + ($1.isFolder ? count($1) : ($1.kind == .attachment ? 1 : 0)) }
        }
        guard let item = root.item(at: path), item.isFolder else { return 0 }
        return count(item)
    }

    /// Moves a note or a folder to the trash of the vault (`.trash/` in the vault; what lies there longer than 30 days is emptied, see `VaultSession+Trash.swift`). What is
    /// typed in the open note is written first (in this window and in the other windows of the vault), the editors
    /// of the item are closed, and so are the tabs that show it.
    @discardableResult
    public func moveToTrash(_ path: String) async throws -> TrashedItem {
        let trashed = try await trashItem(path)
        offerUndo(of: trashed)
        recordPathChange(removed: [path])
        persistWorkspace()
        return trashed
    }

    /// The move itself, without the offer of the undo: ``moveToTrash(_:)`` and the move of a selection (one undo for
    /// all of it, `VaultSession+BulkItems.swift`) are built on it.
    func trashItem(_ path: String) async throws -> TrashedItem {
        guard let item = root.item(at: path), !path.isEmpty else { throw ItemError.notFound(path) }
        try refuseLocked(path)
        // The key of the locked notes is in use until the item is in the trash (the scan of the attachments decrypts
        // the notes, the move must not follow a lock): the locking of the notes waits.
        let heldKey = touchesLockedItems(path) || isInLockedFolder(path)
        if heldKey { holdLockedKey() }
        defer { if heldKey { releaseLockedKey() } }
        // Until the move is done, nothing opens the item, no second move starts and no window begins to lock a note
        // of it (the item is held before anything is awaited).
        let windows = [self] + siblingSessions()
        let key = VaultPath.normalized(path)
        for window in windows { window.items.beingTrashed.insert(key) }
        defer { for window in windows { window.items.beingTrashed.remove(key) } }
        // The session is taken now: what only the locked notes use goes with them, read before they are gone. A lock
        // that came since the check refuses the trash instead of leaving the attachments without an owner.
        let attachments = try await attachmentsGoingWith(path, windows: windows)
        // Nothing is closed or moved until every window has written what was typed in it.
        for window in windows { try window.settleNotes(under: path) }
        // The editors go first: a late autosave must not write the note back to where it was.
        let detached = windows.map { (window: $0, shown: $0.detachEditor(under: path)) }
        let vault = vault
        let moment = now()
        let rolesBelow = Dictionary(
            vault.folderRoles.assigned.filter { VaultPath.isDescendant($0.path, of: path) }.map {
                ($0.role.rawValue, $0.path)
            }, uniquingKeysWith: { first, _ in first })
        let trashPath: String
        do {
            trashPath = try await OffMain.job { try vault.moveToTrash(path, at: moment) }.value
        } catch {
            for window in windows { window.items.beingTrashed.remove(key) }
            for (window, shown) in detached { if let shown { window.startOpening(shown) } }
            if let failure = error as? VaultError, case .notFound = failure { throw ItemError.notFound(path) }
            throw ItemError.other(TrashErrorText.message(error))
        }
        var trashed = TrashedItem(
            path: path, trashPath: trashPath, isFolder: item.isFolder, name: item.displayName,
            roles: rolesBelow, file: TrashedFile(at: trashPath, in: vault))
        // The protected attachments follow the notes; one that cannot be moved stays where it is.
        for attachment in attachments {
            guard let moved = try? await OffMain.job({ try vault.moveToTrash(attachment, at: moment) }).value else {
                continue
            }
            trashed.others.append(
                TrashedItem(
                    path: attachment, trashPath: moved, isFolder: false, name: VaultPath.name(of: attachment),
                    roles: [:], file: TrashedFile(at: moved, in: vault)))
            forget(attachment)
        }
        if item.isFolder {
            // The notes inside count from now: they are listed once so that each is first seen at this moment.
            Task { _ = try? await OffMain.job { try vault.listTrash(now: moment) }.value }
        }
        for window in windows.dropFirst() { await window.itemWasTrashed(path) }
        forget(path)
        await reload()
        await handle(
            [item.isFolder ? .subtreeChanged(path) : .changed(path), .subtreeChanged(VaultPath.parent(of: path))]
                + attachments.map { .changed($0) })
        return trashed
    }

    /// The note of another window of the vault went to the trash: this window lets go of it.
    private func itemWasTrashed(_ path: String) async {
        forget(path)
        await reload()
        recordPathChange(removed: [path])
        persistWorkspace()
    }

    /// The protected attachments that go to the trash with `path`. Who else uses an attachment is read from the files:
    /// what is typed in any window is written first, and when that fails the attachments stay where they are (an
    /// unsaved link may point to them).
    private func attachmentsGoingWith(_ path: String, windows: [VaultSession]) async throws -> [String] {
        guard allWindowsAreSaved() else { return [] }
        // A lock that came since the check refuses the trash instead of leaving the attachments without an owner.
        guard let found = await exclusiveProtectedAttachments(under: path, session: lockedNotesAccess()?.session) else {
            throw ItemError.lockedNote
        }
        return found
    }

    /// Writes what is typed in every window of the vault; `false` when something could not be written. The one
    /// preparation of the vault for what reads the files and decides (a plan, its apply, the trash).
    func allWindowsAreSaved() -> Bool {
        ([self] + siblingSessions()).allSatisfy { $0.hasNothingUnsaved() }
    }

    /// Writes what is typed in this window (the open note and the notes closed with a failed write); `false` when
    /// something could not be written.
    func hasNothingUnsaved() -> Bool {
        var notes = unsavedClosedNotes
        if let open = openNote { notes.append(open) }
        for note in notes {
            note.flushNow()
            if note.isDirty || note.conflict != nil { return false }
        }
        return true
    }

    /// Writes what is typed under `path` (in the open note and in notes that were closed with a failed write), or
    /// refuses: a trash that would lose it, or whose note a late save would write back, does not happen.
    private func settleNotes(under path: String) throws {
        try settleClosedNotes(under: path)
        guard let shown = openNotePath, VaultPath.isDescendant(shown, of: path), let open = openNote else { return }
        if open.conflict != nil { throw ItemError.unsavedConflict }
        open.flushNow()
        if open.conflict != nil { throw ItemError.unsavedConflict }
        if open.isDirty { throw ItemError.unsavedChanges }
    }

    /// Closes the editor when it shows a note at or under `path`; returns that note, to open it again when the
    /// move fails.
    private func detachEditor(under path: String) -> String? {
        guard let shown = openNotePath, VaultPath.isDescendant(shown, of: path) else { return nil }
        noteTask?.cancel()
        pendingReveal = nil
        closeOpenNote()
        note = .none
        return shown
    }

    /// Takes the last trashed item (or all the items of the last step, when a selection went to the trash) back to
    /// where it was; refuses an item when something is there now, and the others still come back.
    public func restoreLastTrashed() async throws {
        guard let trashed = items.lastTrashed else { return }
        let vault = vault
        let all = [trashed] + trashed.others
        var restored: [TrashedItem] = []
        var left: [TrashedItem] = []
        var firstFailure: ItemError?
        for item in all.reversed() {
            do {
                try await OffMain.job { try Self.restore(item, in: vault) }.value
                restored.append(item)
            } catch {
                left.append(item)
                let failure = (error as? ItemError) ?? ItemError.other(TrashErrorText.message(error))
                firstFailure = firstFailure ?? failure
            }
        }
        if let firstFailure, restored.isEmpty { throw firstFailure }
        // Another item may have been trashed meanwhile: its undo stays. What did not come back stays on offer (the
        // items in their old order), until it has.
        if items.lastTrashed == trashed {
            if var first = left.reversed().first {
                first.others = Array(left.reversed().dropFirst())
                offerUndo(of: first)
            } else {
                dismissLastTrashed()
            }
        }
        await reload()
        await handle(
            restored.flatMap {
                [
                    $0.isFolder ? VaultChange.subtreeChanged($0.path) : .changed($0.path),
                    .subtreeChanged(VaultPath.parent(of: $0.path)),
                ]
            })
        // What lay in a folder that was protected meanwhile is plain text again: it is locked like any moved note.
        let autoLock = await lockMovedNotes(restored.map { (from: $0.trashPath, to: $0.path) })
        if !autoLock.failed.isEmpty { unprotectedMovedNotes = autoLock.failed }
        persistWorkspace()
        if let firstFailure { throw firstFailure }
    }

    /// One atomic rename (`Vault.restoreFromTrash`): the item never exists twice, nothing is replaced, and there is
    /// no moment between the check of the place and the move in which something else could take it. The folder
    /// roles that the trash took away come back unless somebody gave the role away, and so do the marks of the journals.
    nonisolated private static func restore(_ trashed: TrashedItem, in vault: Vault) throws {
        let roles = Dictionary(
            trashed.roles.compactMap { name, path in FolderRole(rawValue: name).map { ($0, path) } },
            uniquingKeysWith: { first, _ in first })
        if let file = trashed.file, file != TrashedFile(at: trashed.trashPath, in: vault) {
            throw ItemError.notFound(trashed.trashPath)
        }
        do {
            try vault.restoreFromTrash(trashed.trashPath, to: trashed.path, roles: roles)
        } catch VaultError.alreadyExists {
            throw ItemError.restoreTargetExists(trashed.path)
        } catch VaultError.notFound {
            throw ItemError.notFound(trashed.trashPath)
        }
    }

    /// Notes that were closed with a failed write keep trying to save: they are written now, or the delete is
    /// refused, because their retry would write the file back to where it was.
    private func settleClosedNotes(under path: String) throws {
        let kept = unsavedClosedNotes.filter { VaultPath.isDescendant($0.path, of: path) }
        for note in kept {
            note.flushNow()
            if note.isDirty && (note.conflict != nil || note.writeBlocked) { throw ItemError.unsavedConflict }
            if note.isDirty { throw ItemError.unsavedChanges }
        }
        unsavedClosedNotes.removeAll { !$0.isDirty || VaultPath.isDescendant($0.path, of: path) }
    }

    // MARK: - New folder

    /// Creates a folder called `name` (a number is added when the name is taken) in `folder`, expands the folders
    /// above it and selects it. Returns its path.
    @discardableResult
    public func makeFolder(named name: String, in folder: String = "") async throws -> String {
        let base = Self.fileName(forTitle: name)
        guard !base.isEmpty else { throw ItemError.invalidName }
        if isHeldByMove(folder) { throw ItemError.beingMoved }
        let vault = vault
        let made = await OffMain.job { () -> Result<String, ItemError> in
            for number in 1..<1000 {
                let path = VaultPath.join(folder, number == 1 ? base : "\(base) \(number)")
                if FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + path) { continue }
                do {
                    if !folder.isEmpty { try vault.createDirectory(at: folder) }
                    // Exclusively: a folder that another window made a moment ago is not taken for this one.
                    try FileManager.default.createDirectory(
                        at: vault.url(for: path), withIntermediateDirectories: false)
                } catch CocoaError.fileWriteFileExists {
                    continue
                } catch {
                    return .failure(.other((error as NSError).localizedDescription))
                }
                // A journal deleted outside Note62 does not come to life in a new folder of its name.
                try? JournalStore(vault: vault).remove(path)
                return .success(path)
            }
            return .failure(.alreadyExists(VaultPath.join(folder, base)))
        }.value
        let path = try made.get()
        await reload()
        reveal(path)
        return path
    }

    /// True when `path` is, or lies in, an item that is being locked or moved to the trash in this window or another
    /// one: nothing opens it, writes it or creates something in it until that is done. Compared by path components
    /// (`Work` holds `Work/D.md`, not `Workshop/D.md`).
    func isHeldByMove(_ path: String) -> Bool {
        let held = { (entry: String) in VaultPath.isDescendant(path, of: entry) }
        return pathsBeingLocked.contains(where: held) || items.beingTrashed.contains(where: held)
    }

    /// Locked notes (and folders that hold them) go to the trash in an unlocked session only (docs/16).
    func refuseLocked(_ path: String) throws {
        if let busy = busyError(for: path) { throw busy }
        refreshLockedFolders()
        let holdsLockedFolder = lockedFolders.contains { VaultPath.isDescendant($0, of: path) }
        guard isLockedPath(path) || isInLockedFolder(path) || holdsLockedFolder || containsLockedNote(path) else {
            return
        }
        // Locked notes are encrypted files that the trash keeps as they are, but what only they use goes with them,
        // which is read from their text: in an unlocked session only.
        if lockedNotesAccess() == nil { throw ItemError.lockedNote }
        if vault.touchesClosedJournal(path) { throw ItemError.closedJournal }
    }

    /// A note that is being encrypted still has its plain name, and a window that does not run the locking does not
    /// know; a move to the trash that is on its way holds the item too. `nil` when nothing holds `path` (or an item
    /// below it, or a folder above it) in any window of the vault.
    func busyError(for path: String) -> ItemError? {
        for window in [self] + siblingSessions() {
            let overlaps = { (other: String) in
                VaultPath.isDescendant(other, of: path) || VaultPath.isDescendant(path, of: other)
            }
            if window.pathsBeingLocked.contains(where: overlaps) { return .beingLocked }
            if window.items.beingTrashed.contains(where: overlaps) { return .beingMoved }
        }
        return nil
    }

    func containsLockedNote(_ path: String) -> Bool {
        func any(_ item: TreeItem) -> Bool { item.children.contains { $0.isLocked || ($0.isFolder && any($0)) } }
        guard let item = root.item(at: path) else { return false }
        return item.isLocked || any(item)
    }

    /// Everything that remembers the item or what lies in it lets go of it. The tabs that show a note of it are
    /// closed; the other tabs only lose the entries of their history that point into it.
    private func forget(_ path: String) {
        let below = { (other: String) in VaultPath.isDescendant(other, of: path) }
        let showing = tabs.filter { tab in tab.path.map(below) ?? false }.map(\.id)
        forgetFavorites(under: path)
        expanded = expanded.filter { !below($0) }
        recentPaths.removeAll(where: below)
        recentsStore?.save(recentPaths, vault: vault.id)
        for index in tabs.indices { tabs[index].history.removeNotes(under: path) }
        changeSelection { $0.remove(under: path) }
        if let selected = selection, below(selected) { selection = nil }
        showingWhatIsLeft {
            if let shown = openAttachmentPath, below(shown) { openAttachmentPath = nil }
            closeTabs(Set(showing))
        }
    }
}

extension VaultSession {
    public func toggle(_ path: String) { setExpanded(path, !expanded.contains(path)) }
}
