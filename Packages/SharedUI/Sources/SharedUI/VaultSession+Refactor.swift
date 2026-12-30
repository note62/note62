import Foundation
import IndexKit
import LockKit
import VaultKit

// Renaming and moving notes, attachments and folders with the links fixed (docs/02, docs/01): the plan is made
// by `LinkRefactor`, the user sees what changes, and the operation can be taken back.
//
// The index does not know the text of locked notes (docs/16). A rename or a move that touches a locked note (or a
// folder that holds one) works only in an unlocked session: the notes are read in memory, the links in them and to them
// are fixed like in any note, and what is written back is encrypted again (`VaultSession+LockedRefactor.swift`). A
// change that does not touch a locked note does not read them: links in them are not fixed, which the preview says.

/// What the user asks for.
public enum RefactorRequest: Sendable, Equatable {
    /// Gives the item (a note, an attachment or a folder) a new name; for a note without `.md`.
    case rename(path: String, name: String)
    /// Moves the item into `folder` (`""` is the root of the vault).
    case move(path: String, folder: String)

    public var path: String {
        switch self {
        case .rename(let path, _), .move(let path, _): path
        }
    }
}

/// Why a rename or a move could not be done.
public enum RefactorError: Error, Equatable, Sendable {
    /// There is no index (it is still being built, or it failed): the links to the item are not known.
    case indexUnavailable
    /// The name is empty or has nothing that can be a file name.
    case invalidName
    /// The open note has an unresolved conflict with the file on disk; settle it first.
    case unsavedConflict
    /// The item is, or holds, a locked note (or a protected attachment, or a locked folder), and the session is locked:
    /// unlock it first.
    case lockedNote
    /// The item is, holds or lies in a protected journal that is closed: open the journal first.
    case closedJournal
    /// The item is (or holds) a protected attachment: plain notes link to it by its plain name, which the index and
    /// the rewriting of links do not know, so the links would break silently.
    case protectedAttachment
    /// A note that the change touches is being encrypted: nothing is written until it is done.
    case noteBeingLocked
    /// The item is on its way to the trash.
    case beingTrashed
    /// What `LinkRefactor` said.
    case refactor(LinkRefactorError)
    case other(String)
}

/// A plan the user can look at before it is done.
public struct RefactorPreview: Sendable, Equatable {
    public let request: RefactorRequest
    /// The plan: moves, rewritten notes and warnings.
    public let plan: LinkChangePlan
    /// The notes locked in this vault. Their links are not in the index, so they are not fixed.
    public let lockedNoteCount: Int
    /// Notes of closed journals (plain names): their links are fixed, but nothing of their text is shown.
    var hiddenNotes: Set<String> = []
    /// The paths after the operation, by what is moved.
    public var changedNoteCount: Int { plan.changedNoteCount }
    public var rewrittenLinkCount: Int { plan.rewrittenLinkCount }

    /// The rename or move touches no other note, so there is nothing to confirm.
    public var isTrivial: Bool { plan.edits.isEmpty && plan.warnings.isEmpty && lockedNoteCount == 0 }

    /// The change of a note that the dialog shows as an example; `nil` when its text must not be shown.
    public func shownRewrite(of edit: PlannedNoteEdit) -> LinkRewrite? {
        hiddenNotes.contains(edit.path) ? nil : edit.rewrites.first
    }

    /// The new path of the item itself.
    public var destination: String {
        plan.moves.first { $0.reason == .requested }?.to ?? request.path
    }
}

/// What a rename or a move did, kept for the undo.
public struct RefactorOutcome: Sendable, Equatable {
    public let request: RefactorRequest
    public let receipt: LinkChangeReceipt
    public let changedNoteCount: Int
    public let rewrittenLinkCount: Int
    /// The new path of the item.
    public let destination: String
    /// What it did to the excluded folders.
    var exclusions = ExclusionMove()

    /// The outcome without the text of the locked notes that the receipt holds (for what outlives the unlocking).
    func discardingLockedText() -> RefactorOutcome {
        RefactorOutcome(
            request: request, receipt: receipt.discardingLockedText(), changedNoteCount: changedNoteCount,
            rewrittenLinkCount: rewrittenLinkCount, destination: destination, exclusions: exclusions)
    }
}

/// What the window showed before a refactor wrote files: the selection and the attachment, put back when the tree is
/// scanned again (a scan of the watcher may have come first and shown a tree without the moved items).
struct ShownState {
    let selection: String?
    let attachment: String?
    let tree: TreeSelection
}

extension VaultSession {
    // MARK: - Plan

    /// Saves what is open, makes the index current and plans the operation. Nothing is written.
    public func planRefactor(
        _ request: RefactorRequest, keepingInPlace: Set<String> = []
    ) async throws -> RefactorPreview {
        // A protected attachment itself is not renamed or moved, whatever the state of the lock.
        if let item = root.item(at: request.path), item.kind == .attachment, item.isProtectedAttachment {
            throw RefactorError.protectedAttachment
        }
        let touchesLocked = touchesLockedItems(request.path)
        if touchesLocked, locks.currentSession == nil { throw RefactorError.lockedNote }
        if touchesLocked, vault.touchesClosedJournal(request.path) { throw RefactorError.closedJournal }
        // A folder with protected attachments is moved in an unlocked session (the links to them are known then); a
        // protected attachment itself is not moved yet.
        let blocking = root.item(at: request.path).map {
            ($0.kind == .attachment || !touchesLocked) && Self.holdsProtectedAttachment($0)
        }
        if blocking == true { throw RefactorError.protectedAttachment }
        try refuseWhileLocking([request.path])
        // Another window may be locking the note, or moving it to the trash.
        if let busy = busyError(for: request.path) {
            throw busy == .beingMoved ? RefactorError.beingTrashed : RefactorError.noteBeingLocked
        }
        try prepareVaultForPlan()
        // The key is taken after the waiting for the index, and the locking waits until the plan is made.
        let tools = try await refactorTools(needsLocked: touchesLocked, for: [request.path])
        let (refactor, held) = (tools.refactor, tools.held)
        defer { if held { releaseLockedKey() } }
        let source = request.path
        let plan: LinkChangePlan
        do {
            switch request {
            case .rename(_, let name):
                var target = try Self.itemName(name, like: root.item(at: source))
                // A locked note keeps being one: the file has the suffix of locked files.
                if isLockedPath(source) { target += Vault.lockedSuffix }
                try refuseLockedSibling(VaultPath.join(VaultPath.parent(of: source), target), of: source)
                plan = try await refactor.planRename(source, to: target)
            case .move(_, let folder):
                let target = VaultPath.join(folder, VaultPath.name(of: source))
                try refuseLockedSibling(target, of: source)
                plan = try await refactor.planMove(from: source, to: target, keepingInPlace: keepingInPlace)
            }
        } catch let error as RefactorError {
            throw error
        } catch let error as LinkRefactorError {
            throw RefactorError.refactor(error)
        } catch {
            throw RefactorError.other((error as NSError).localizedDescription)
        }
        if root.item(at: source)?.isFolder == true, let move = plan.moves.first(where: { $0.reason == .requested }) {
            try refuseJournalMove(from: move.from, to: move.to)
        }
        // The notes may have been locked while the plan was made: its pieces of locked text are not shown then.
        if plan.usesLockedNotes, locks.currentSession == nil {
            throw RefactorError.lockedNote
        }
        // Locked notes that were read have their links fixed: nothing is left to warn about.
        return RefactorPreview(
            request: request, plan: plan, lockedNoteCount: plan.usesLockedNotes ? 0 : lockedNoteCount,
            hiddenNotes: Set(plan.edits.filter { $0.isLocked && vault.isInClosedJournal($0.path) }.map(\.path)))
    }

    /// Whether `item` is a protected attachment (`pic.png.n62lock`) or a folder with one somewhere below.
    private static func holdsProtectedAttachment(_ item: TreeItem) -> Bool {
        if item.kind == .attachment { return LockedAttachment.plainName(of: item.name) != nil }
        return item.children.contains { holdsProtectedAttachment($0) }
    }

    /// Whether the file or folder `path` holds a protected attachment now, by what is on the disk (not the tree).
    func holdsProtectedAttachmentOnDisk(_ path: String) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return false }
        guard isFolder.boolValue else { return LockedAttachment.isProtected(url.lastPathComponent) }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            if LockedAttachment.isProtected(file.lastPathComponent) { return true }
        }
        return false
    }

    /// A note must not take the name of a locked note (`B.md` beside `B.md.n62lock`): both would be the note `B`. An
    /// attachment must not take the plain name of a protected one (`pic.png` beside `pic.png.n62lock`): the preview
    /// serves the plain file before the protected twin, so the notes would show the wrong image.
    private func refuseLockedSibling(_ destination: String, of source: String) throws {
        // A locked note is checked by `LinkRefactor` (both the plain and the locked file of the name).
        guard !isLockedPath(source), let kind = root.item(at: source)?.kind, kind == .note || kind == .attachment
        else { return }
        let locked = destination + Vault.lockedSuffix
        let onDisk = FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + locked)
        if root.item(at: locked) != nil || onDisk {
            throw RefactorError.refactor(.destinationExists(destination))
        }
    }

    /// The notes of the vault that are locked.
    var lockedNoteCount: Int {
        func count(_ item: TreeItem) -> Int {
            item.children.reduce(0) { $0 + (($1.isLocked ? 1 : 0) + ($1.isFolder ? count($1) : 0)) }
        }
        return count(root)
    }

    /// The file name for a new name typed by the user: notes keep `.md`.
    nonisolated static func itemName(_ typed: String, like item: TreeItem?) throws -> String {
        var name = fileName(forTitle: typed)
        guard !name.isEmpty else { throw RefactorError.invalidName }
        if item?.kind == .note, !name.lowercased().hasSuffix(".md") { name += ".md" }
        guard name.lowercased() != ".md" else { throw RefactorError.invalidName }
        return name
    }

    /// A note that is being encrypted is replaced by its locked file, and what is written to the plain one meanwhile
    /// is lost with it: a rename, a move or a rewrite of links that touches such a note (or a folder with one) waits.
    private func refuseWhileLocking(_ paths: [String]) throws {
        for path in paths where !pathsBeingLocked.isEmpty {
            let key = VaultPath.normalized(path)
            let touches = pathsBeingLocked.contains {
                VaultPath.isDescendant($0, of: key) || VaultPath.isDescendant(key, of: $0)
            }
            if touches { throw RefactorError.noteBeingLocked }
        }
    }

    /// The check right before writing: since the preview another window may have begun to lock or to trash one of
    /// the paths (or a folder that holds it), and then nothing is written.
    private func refuseWhileBusy(_ paths: [String]) throws {
        try refuseWhileLocking(paths)
        for path in paths {
            guard let busy = busyError(for: path) else { continue }
            throw busy == .beingMoved ? RefactorError.beingTrashed : RefactorError.noteBeingLocked
        }
    }

    /// Before every plan, every apply and every undo of a rename or a move: what is typed is written in every window
    /// of the vault, because the plan, and the check of what it stood on, read the files. When something cannot be
    /// written (a conflict with the file, a failed write) nothing is done: the editor asks the user first.
    private func prepareVaultForPlan() throws {
        guard allWindowsAreSaved() else { throw RefactorError.unsavedConflict }
    }

    /// What ``refactorTools(needsLocked:for:)`` gives.
    struct RefactorTools {
        let refactor: LinkRefactor
        let indexer: VaultIndexer
        let held: Bool

    }

    /// The tools of a plan, an apply or an undo. With `needsLocked` the notes must be unlocked after the waiting for
    /// the index (`.lockedNote` otherwise), and the key is taken then, not before: a session that locked meanwhile
    /// gives no key. `held`: the lock of the notes waits (``holdLockedKey()``) until the caller is done, which
    /// the caller then ends with ``releaseLockedKey()``. A journal of `paths` that closed during the waiting refuses
    /// the work (`.closedJournal`); from the hold on none closes.
    private func refactorTools(needsLocked: Bool, for paths: [String]) async throws -> RefactorTools {
        await waitForIndex()
        guard let index, let indexer else { throw RefactorError.indexUnavailable }
        // The index is current when the plan is made (docs/01).
        do { _ = try await indexer.sync() } catch { throw RefactorError.indexUnavailable }
        var access: LockedNotesDisk?
        if needsLocked {
            guard let found = lockedNotesAccess() else { throw RefactorError.lockedNote }
            if paths.contains(where: vault.touchesClosedJournal) { throw RefactorError.closedJournal }
            access = found
            holdLockedKey()
        }
        return RefactorTools(
            refactor: LinkRefactor(vault: vault, index: index, locked: access), indexer: indexer, held: access != nil)
    }

    // MARK: - Apply

    /// Does the plan, tells the index (in the order of docs/01) and updates the tree, the tabs and the open note.
    @discardableResult
    public func applyRefactor(_ preview: RefactorPreview) async throws -> RefactorOutcome {
        try prepareVaultForPlan()
        let plan = preview.plan
        // A plan that read locked notes is done only while the session is unlocked: the key is needed to write them.
        if plan.usesLockedNotes {
            if locks.currentSession == nil { throw RefactorError.lockedNote }
            if vault.touchesClosedJournal(preview.request.path) { throw RefactorError.closedJournal }
        } else if holdsProtectedAttachmentOnDisk(preview.request.path) {
            // The preview may be old: a protected attachment that arrived since (synchronization) counts as well.
            throw RefactorError.protectedAttachment
        }
        // Excluded before a file moves, so nothing can read a new path; whatever stops the move, the list is put right.
        var exclusions = beginExclusionMove(plan.moves.map { ($0.from, $0.to) })
        var moved = false
        defer { if !moved { endExclusionMove(&exclusions, moved: false) } }
        let tools = try await refactorTools(needsLocked: plan.usesLockedNotes, for: [preview.request.path])
        let (refactor, indexer, held) = (tools.refactor, tools.indexer, tools.held)
        defer { if held { releaseLockedKey() } }
        try refuseWhileBusy(
            plan.moves.flatMap { [$0.from, $0.to] }
                + plan.edits.map { $0.isLocked ? $0.path + Vault.lockedSuffix : $0.path })
        let moving = plan.moves.map(\.from)
        pathsInRefactor += moving
        defer { endRefactor(of: moving) }
        let shown = ShownState(selection: selection, attachment: openAttachmentPath, tree: treeSelection)
        let receipt: LinkChangeReceipt
        do {
            receipt = try await OffMain.job { try refactor.apply(plan) }.value
        } catch let error as LinkRefactorError {
            throw RefactorError.refactor(error)
        } catch {
            throw RefactorError.other((error as NSError).localizedDescription)
        }
        moved = true
        let autoLocked = await didChangeFiles(
            moves: receipt.moves.map { ($0.from, $0.to) }, edited: receipt.editedPaths,
            lockedEdited: receipt.lockedEditedPaths, indexer: indexer, rewrites: receipt, shown: shown)
        endExclusionMove(&exclusions, moved: true)
        excludedMemory?.moved(receipt.moves.map { ($0.from, $0.to) })
        let outcome = RefactorOutcome(
            request: preview.request, receipt: receipt, changedNoteCount: preview.changedNoteCount,
            rewrittenLinkCount: preview.rewrittenLinkCount, destination: preview.destination, exclusions: exclusions)
        // A note that was locked on arrival is no longer the file the receipt describes: no undo is offered. Nor is one
        // for a locked note whose links were rewritten: the receipt would keep its text in memory after the lock.
        earlierRefactors = []
        lastRefactor = autoLocked > 0 || receipt.holdsLockedText ? nil : outcome
        return outcome
    }

    /// The bar that offers the undo is closed; the operation stays as it is.
    public func dismissLastRefactor() {
        earlierRefactors = []
        lastRefactor = nil
    }

    /// ⌘Z of a rename or a move: the notes get their old text and the files move back. Refuses when a note was
    /// edited since. After a move of several items (one step) it takes them all back, the last one first; when one
    /// cannot be taken back, those that were are done and the rest stays on offer.
    public func undoLastRefactor() async throws {
        while let outcome = lastRefactor {
            try await undoOne(outcome)
            lastRefactor = earlierRefactors.popLast()
        }
    }

    private func undoOne(_ outcome: RefactorOutcome) async throws {
        try prepareVaultForPlan()
        let receipt = outcome.receipt
        if receipt.usesLockedNotes {
            if locks.currentSession == nil { throw RefactorError.lockedNote }
            if receipt.moves.contains(where: { vault.touchesClosedJournal($0.to) }) {
                throw RefactorError.closedJournal
            }
        }
        var exclusions = beginExclusionMove(receipt.moves.map { ($0.to, $0.from) })
        var moved = false
        defer { if !moved { endExclusionMove(&exclusions, moved: false) } }
        let tools = try await refactorTools(needsLocked: receipt.usesLockedNotes, for: receipt.moves.map(\.to))
        let (refactor, indexer, held) = (tools.refactor, tools.indexer, tools.held)
        defer { if held { releaseLockedKey() } }
        try refuseWhileBusy(receipt.moves.flatMap { [$0.from, $0.to] } + receipt.editedPaths)
        let moving = receipt.moves.map(\.to)
        pathsInRefactor += moving
        defer { endRefactor(of: moving) }
        let shown = ShownState(selection: selection, attachment: openAttachmentPath, tree: treeSelection)
        prepareExclusionUndo(outcome.exclusions, edited: receipt.editedPaths)
        let undone: LinkChangeReceipt
        do {
            undone = try await OffMain.job { try refactor.undo(receipt) }.value
        } catch let error as LinkRefactorError {
            throw RefactorError.refactor(error)
        } catch {
            throw RefactorError.other((error as NSError).localizedDescription)
        }
        moved = true
        // The undo is an operation of its own: its receipt tells the index what moved back and which notes got
        // their old text (the tasks of those notes keep their ids, docs/01).
        await didChangeFiles(
            moves: undone.moves.map { ($0.from, $0.to) }, edited: undone.editedPaths,
            lockedEdited: undone.lockedEditedPaths, indexer: indexer, rewrites: undone, shown: shown)
        endExclusionMove(&exclusions, moved: true)
        excludedMemory?.moved(undone.moves.map { ($0.from, $0.to) })
    }

    /// The refactor is over: its old paths no longer shield the tabs of vanished notes.
    private func endRefactor(of paths: [String]) {
        for path in paths {
            if let position = pathsInRefactor.firstIndex(of: path) { pathsInRefactor.remove(at: position) }
        }
    }

    /// The files moved and notes were rewritten: the index learns it, the paths of the tabs and the selection
    /// follow, and the tree is rescanned.
    @discardableResult
    private func didChangeFiles(
        moves: [(from: String, to: String)], edited: [String], lockedEdited: [String] = [], indexer: VaultIndexer,
        rewrites: LinkChangeReceipt?, shown: ShownState
    ) async -> Int {
        // Before anything looks at the new paths: a list of journals that follows the tree finds the marks there.
        let lostJournals = remapJournals(moves)
        if !lostJournals.isEmpty { unmarkedJournals = lostJournals }
        if let rewrites { try? await indexer.recordRewrites(rewrites) }
        for move in moves { _ = try? await indexer.recordMove(from: move.from, to: move.to) }
        _ = try? await indexer.apply(edited.map { .changed($0) })
        // The new tree and the new paths of tabs and selection arrive together, so that no event of the
        // watcher sees the old paths in a tree that has the new ones (or the other way round).
        let vault = vault
        let saves = settingsSaves
        let (scanned, journals, settings) = await OffMain.job {
            (Self.scanAll(vault), JournalStore(vault: vault).marks(), VaultSettings.loadIfAvailable(from: vault))
        }.value
        // The roles, the marks and the settings of the templates have followed the folders already: the tree shows
        // their icons right away. What the user set meanwhile stays, and a read of the watch from before is dropped.
        applyFolderRoles(to: saves == settingsSaves ? settings ?? loadedSettings : loadedSettings)
        settingsSaves += 1
        followJournals(journals)
        if case .success(let tree) = scanned { setRoot(tree) }
        // The watcher may have shown a tree without the moved items before this: the selection is what it was.
        items.treeSelection = shown.tree
        selection = shown.selection
        openAttachmentPath = shown.attachment
        remapPaths(moves)
        // A locked note that was rewritten is told to the windows (an open editor reads it again), never to the index.
        var changes: [VaultChange] = (edited + lockedEdited).map { .changed($0) }
        for move in moves {
            changes.append(.subtreeChanged(VaultPath.parent(of: move.from)))
            changes.append(.subtreeChanged(VaultPath.parent(of: move.to)))
        }
        await handle(changes)
        let unmarked = remapLockedFolders(moves)
        moveJournalsOfShortcuts(moves)
        if !unmarked.isEmpty { unmarkedFolders = unmarked }
        let autoLock = await lockMovedNotes(moves)
        if !autoLock.failed.isEmpty { unprotectedMovedNotes = autoLock.failed }
        indexRevision += 1
        return autoLock.locked
    }

    // MARK: - Paths follow the moves

    /// The path an item has after the moves.
    nonisolated static func moved(_ path: String, by moves: [(from: String, to: String)]) -> String {
        for move in moves where VaultPath.isDescendant(path, of: move.from) {
            let rest = VaultPath.components(path).dropFirst(VaultPath.components(move.from).count)
            return ([move.to] + rest).joined(separator: "/")
        }
        return path
    }

    /// Tabs, history, selection, expanded folders and recents get the new paths; the open note is read again
    /// from its new place (its text was saved before the move, so nothing is lost).
    func remapPaths(_ moves: [(from: String, to: String)]) {
        let map = { (path: String) in Self.moved(path, by: moves) }
        for observer in observers.moves.values { observer(moves) }
        followInVersionHistory(moves)
        for index in tabs.indices { tabs[index].history.remapPaths(map) }
        mergeDuplicateTabs()
        recentPaths = recentPaths.map(map)
        recentsStore?.save(recentPaths, vault: vault.id)
        expanded = Set(expanded.map(map))
        changeSelection { $0.remap(map) }
        selection = selection.map(map)
        openAttachmentPath = openAttachmentPath.map(map)
        remapFavorites(moves)
        remapHomePage(moves)
        remapJournalDrafts(moves)
        recordPathChange(moves: moves)
        if let path = note.path, map(path) != path {
            let newPath = map(path)
            noteTask?.cancel()
            closeOpenNote()
            note = .loading(path: newPath)
            pendingReveal = nil
            loadNote(newPath)
        }
        persistWorkspace()
    }

    /// The versions of the moved notes follow them (also for a vault without synchronization; the history is the one
    /// the synchronization and the write tools of the MCP server use). One move after another, off the main thread.
    private func followInVersionHistory(_ moves: [(from: String, to: String)]) {
        guard let directory = versionHistoryDirectory, !moves.isEmpty else { return }
        let previous = versionHistoryMove
        versionHistoryMove = Task {
            await previous?.value
            let history = SharedVersionHistories.history(directory: directory, deviceName: SyncServices.deviceName())
            await HistoryMoves.apply(moves, to: history)
        }
    }

    // MARK: - Models for the UI

    /// The state of the rename dialog of the item at `path`; `nil` for what cannot be renamed (the root). A locked
    /// note can be renamed in an unlocked session (``needsUnlock(toChange:)``).
    public func renameModel(for path: String) -> RefactorModel? {
        guard root.item(at: path) != nil, !path.isEmpty else { return nil }
        return RefactorModel(session: self, path: path, kind: .rename)
    }

    /// The model of a move of `path` into `folder`; `nil` when the item is not movable or is there already.
    public func moveModel(for path: String, into folder: String) -> RefactorModel? {
        guard canMove(path, into: folder) else { return nil }
        let model = RefactorModel(session: self, path: path, kind: .move)
        model.destinationFolder = folder
        model.autoSubmit = true
        return model
    }

    /// Whether a move of `path` into `folder` changes something: not into the folder it is in, nor a folder into itself.
    func canMove(_ path: String, into folder: String) -> Bool {
        !path.isEmpty && VaultPath.normalized(VaultPath.parent(of: path)) != VaultPath.normalized(folder)
            && !VaultPath.isDescendant(folder, of: path) && root.item(at: path) != nil
    }

    /// The dialog of a move whose folder the user chooses (it starts at the folder the item is in).
    public func moveChooser(for path: String) -> RefactorModel? {
        guard root.item(at: path) != nil, !path.isEmpty else { return nil }
        let model = RefactorModel(session: self, path: path, kind: .move)
        model.destinationFolder = VaultPath.parent(of: path)
        return model
    }

    /// Every folder of the vault, for the choice of a destination (the attachment folders are not offered, nor
    /// folders whose name starts with a dot and what is inside them, #613).
    public var allFolders: [String] {
        var result: [String] = []
        func walk(_ item: TreeItem) {
            for child in item.children where child.isFolder && !child.isHiddenFolder {
                result.append(child.id)
                walk(child)
            }
        }
        walk(root)
        return result
    }
}
