import Foundation
import Observation
import VaultKit

// Pinned notes, the trash of the vault with its undo, and the paths that changed (docs/09, "iPhone"). Renaming and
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
    /// The pinned notes among the item (the item itself, or the notes of a folder): the undo pins them again.
    let pinned: [String]
}

/// Why a note or a folder could not be pinned, trashed or taken back from the trash.
public enum ItemError: Error, Equatable, Sendable {
    case notFound(String)
    /// Locked notes (and folders that hold them) are not trashed from here.
    case lockedNote
    /// The open note could not be written, so deleting it would lose what was typed.
    case unsavedChanges
    /// The open note has an unresolved conflict with the file on disk; settle it first.
    case unsavedConflict
    /// Something took the place of the item meanwhile; it stays in the trash.
    case restoreTargetExists(String)
    case other(String)
}

/// The state of ``VaultSession`` that the item management adds (`VaultSession.swift` has no room for more).
@MainActor
@Observable
final class ItemTracking {
    var pinned: [String] = []
    var lastTrashed: TrashedItem?
    var pathChange = PathChange()
}

extension VaultSession {
    // MARK: - Pinned notes

    /// The pinned notes that exist, in the order they were pinned.
    public var pinnedNotes: [String] {
        items.pinned.filter { root.item(at: $0)?.kind == .note }
    }

    public func isPinned(_ path: String) -> Bool {
        let key = VaultPath.normalized(path)
        return items.pinned.contains { VaultPath.normalized($0) == key }
    }

    /// Pins or unpins a note. The pins belong to this device, like the tabs.
    public func setPinned(_ path: String, _ pinned: Bool) {
        guard root.item(at: path)?.kind == .note else { return }
        let key = VaultPath.normalized(path)
        items.pinned.removeAll { VaultPath.normalized($0) == key }
        if pinned { items.pinned.append(path) }
        persistWorkspace()
    }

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

    /// Moves a note or a folder to the trash of the vault (`.trash/`, kept for 30 days). What is typed in the open
    /// note is written first, and the note is closed when it is the item or lies in it.
    @discardableResult
    public func moveToTrash(_ path: String) async throws -> TrashedItem {
        guard let item = root.item(at: path), !path.isEmpty else { throw ItemError.notFound(path) }
        try refuseLocked(path)
        let shown = openNotePath.flatMap { VaultPath.isDescendant($0, of: path) ? $0 : nil }
        if let open = openNote, shown != nil {
            if open.conflict != nil { throw ItemError.unsavedConflict }
            open.flushNow()
            if open.conflict != nil { throw ItemError.unsavedConflict }
            if open.isDirty { throw ItemError.unsavedChanges }
        }
        // The editor goes first: a late autosave must not write the note back to where it was.
        if shown != nil {
            noteTask?.cancel()
            pendingReveal = nil
            closeOpenNote()
            note = .none
        }
        let vault = vault
        let trashPath: String
        do {
            trashPath = try await OffMain.job { try vault.moveToTrash(path) }.value
        } catch {
            if let shown { startOpening(shown) }
            if let failure = error as? VaultError, case .notFound = failure { throw ItemError.notFound(path) }
            throw ItemError.other((error as NSError).localizedDescription)
        }
        let trashed = TrashedItem(
            path: path, trashPath: trashPath, isFolder: item.isFolder, name: item.displayName,
            pinned: items.pinned.filter { VaultPath.isDescendant($0, of: path) })
        forget(path)
        await reload()
        await handle([
            item.isFolder ? .subtreeChanged(path) : .changed(path), .subtreeChanged(VaultPath.parent(of: path)),
        ])
        items.lastTrashed = trashed
        recordPathChange(removed: [path])
        persistWorkspace()
        return trashed
    }

    /// Takes the last trashed item back to where it was; refuses when something is there now.
    public func restoreLastTrashed() async throws {
        guard let trashed = items.lastTrashed else { return }
        let vault = vault
        do {
            try await OffMain.job { try Self.restore(trashed, in: vault) }.value
        } catch let failure as ItemError {
            throw failure
        } catch {
            throw ItemError.other((error as NSError).localizedDescription)
        }
        items.pinned.append(contentsOf: trashed.pinned.filter { !isPinned($0) })
        items.lastTrashed = nil
        await reload()
        await handle(
            [
                trashed.isFolder ? .subtreeChanged(trashed.path) : .changed(trashed.path),
                .subtreeChanged(VaultPath.parent(of: trashed.path)),
            ])
        persistWorkspace()
    }

    /// A rename, not a copy: the item never exists twice, and nothing is replaced.
    nonisolated private static func restore(_ trashed: TrashedItem, in vault: Vault) throws {
        let source = vault.rootURL.appendingPathComponent(trashed.trashPath)
        let target = vault.rootURL.appendingPathComponent(trashed.path)
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw ItemError.notFound(trashed.trashPath) }
        guard lstat(target.path, &info) != 0 else { throw ItemError.restoreTargetExists(trashed.path) }
        let parent = VaultPath.parent(of: trashed.path)
        if !parent.isEmpty { try vault.createDirectory(at: parent) }
        try FileManager.default.moveItem(at: source, to: target)
    }

    /// Locked notes are encrypted files that the trash would keep as they are, but their folders carry marks and
    /// keys that this move does not follow: they stay where they are for now.
    private func refuseLocked(_ path: String) throws {
        refreshLockedFolders()
        let holdsLockedFolder = lockedFolders.contains { VaultPath.isDescendant($0, of: path) }
        if isLockedPath(path) || isInLockedFolder(path) || holdsLockedFolder || containsLockedNote(path) {
            throw ItemError.lockedNote
        }
    }

    private func containsLockedNote(_ path: String) -> Bool {
        func any(_ item: TreeItem) -> Bool { item.children.contains { $0.isLocked || ($0.isFolder && any($0)) } }
        guard let item = root.item(at: path) else { return false }
        return item.isLocked || any(item)
    }

    /// Everything that remembers the item or what lies in it lets go of it.
    private func forget(_ path: String) {
        let below = { (other: String) in VaultPath.isDescendant(other, of: path) }
        items.pinned.removeAll(where: below)
        expanded = expanded.filter { !below($0) }
        recentPaths.removeAll(where: below)
        recentsStore?.save(recentPaths, vault: vault.id)
        for index in tabs.indices { tabs[index].history.removeNotes(under: path) }
        if let selected = selection, below(selected) { selection = nil }
        if let shown = openAttachmentPath, below(shown) { openAttachmentPath = nil }
    }
}
