import Foundation
import IndexKit
import LockKit
import VaultKit

// Renaming, moving and trashing locked notes (docs/16, "Přejmenování a přesun jiných poznámek"): only in an unlocked
// session. The text of a locked note is decrypted in memory (links in it and to it are fixed like in any note) and
// what is written back is encrypted again: nothing readable reaches the disk, the index or the history.

/// Locked notes read and written in memory for `LinkRefactor`: decrypted with the unlocked session, encrypted with
/// the public key of the vault.
struct LockedNotesDisk: LockedNoteAccess {
    let vault: Vault
    let session: LockSession
    let key: LockPublicKey

    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The whole inventory of the vault, read once for a plan (who uses a file is decided from it, never from the
    /// tree of the window, which leaves out what could not be listed).
    private final class Inventory: @unchecked Sendable {
        private let lock = NSLock()
        private var tree: TreeItem?

        func tree(of vault: Vault) -> TreeItem? {
            lock.withLock {
                if tree == nil, case .success(let found) = VaultSession.scanInventory(vault) { tree = found }
                return tree
            }
        }
    }
    private let inventory = Inventory()

    private struct Decrypted {
        let url: URL
        /// The encrypted bytes the text was read from: a write is made only while the file still has them.
        let stored: Data
        let plain: Data
        let text: String
    }

    private func decrypted(_ path: String) throws -> Decrypted {
        let url = try vault.url(for: path + Vault.lockedSuffix)
        // A regular file only, never a link or a folder (as the editor reads a locked note).
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw VaultError.invalidPath(path) }
        let stored = try Data(contentsOf: url)
        let plain = try session.decrypt(stored)
        guard let text = NoteText.decode(plain) else { throw VaultError.notUTF8(path) }
        return Decrypted(url: url, stored: stored, plain: plain, text: text)
    }

    func read(_ path: String) throws -> (text: String, hasBOM: Bool) {
        let note = try decrypted(path)
        return (note.text, note.plain.starts(with: Self.bom))
    }

    /// The files a note links to, read as the preview and the protection of attachments read links (the one complete
    /// reading: ``AttachmentProtection/attachments(in:of:index:tree:)``). It throws when the vault cannot be read as a
    /// whole.
    func linkedFiles(in text: String, of note: String) throws -> [String] {
        guard let tree = inventory.tree(of: vault) else {
            throw VaultError.io(path: note, message: "The vault cannot be read as a whole.")
        }
        return AttachmentProtection.attachmentOccurrences(
            in: text, of: note, index: NoteLinkIndex(root: tree), tree: tree)
    }

    /// The files the diagrams of a note include: the same rules as the preview and as "who uses a file" of the trash
    /// (``AttachmentProtection/split(usedBy:of:in:)``). It throws when the vault cannot be read as a whole.
    func includedFiles(in text: String, of note: String) throws -> [String] {
        guard let tree = inventory.tree(of: vault) else {
            throw VaultError.io(path: note, message: "The vault cannot be read as a whole.")
        }
        let usage = AttachmentProtection.includes(
            ofFileAt: note, text: text, tree: tree, vault: vault, session: session)
        // What an include would have pulled in may be unknown (a file that cannot be read, nested too deep): then
        // nothing may be decided on the list.
        guard usage.isComplete else {
            throw VaultError.io(path: note, message: "The includes of the file cannot be read as a whole.")
        }
        return usage.files
    }

    func replace(_ path: String, with text: String, bom: Bool, ifUnchangedFrom expected: String) throws {
        let note = try decrypted(path)
        guard NoteText.normalized(note.text) == NoteText.normalized(expected) else { throw VaultError.conflict(path) }
        let plain = Data((bom ? Self.bom : []) + Array(text.utf8))
        let encrypted = try LockedFile.encrypt(plain, to: key)
        // Only while the file still holds the bytes that were read (a synchronization may have replaced it meanwhile);
        // refused while this note is being locked, or restored from the journal of the transitions (the gate).
        try vault.replaceFile(encrypted, at: path + Vault.lockedSuffix, ifBytesUnchangedFrom: note.stored)
    }
}

extension VaultSession {
    /// Before the key leaves the memory: a rename, a move or an undo that holds it finishes first (milliseconds); then
    /// the open locked note is saved (``prepareToLock()``).
    func mayLockNotes() -> Bool { items.lockedRefactorsRunning == 0 && prepareToLock() }

    /// Every operation that works with the key of the locked notes (a plan, an apply or an undo of a refactor, the trash
    /// of locked notes) holds it between ``holdLockedKey()`` and ``releaseLockedKey()``: the locking of the notes waits
    /// for it, so that nothing decrypts or moves locked notes after the lock. Call it with no `await` between the check
    /// that the notes are unlocked and the hold.
    func holdLockedKey() { items.lockedRefactorsRunning += 1 }
    func releaseLockedKey() {
        items.lockedRefactorsRunning -= 1
        // After the caller is done: a window that went away meanwhile locks its notes now, and a journal that was to
        // close closes.
        guard items.lockedRefactorsRunning == 0 else { return }
        Task {
            lockWaitingForKey()
            closeWaitingJournals()
        }
    }

    /// Locked notes for a refactor or the trash: `nil` while the session is locked (or the vault has no usable key).
    func lockedNotesAccess() -> LockedNotesDisk? {
        guard let unlocked = locks.currentSession, let key = try? locks.publicKey(), key.suite.isSupportedHere else {
            return nil
        }
        return LockedNotesDisk(vault: vault, session: unlocked, key: key)
    }

    /// Whether the rename, the move or the trash of `path` works with locked items: the item is a locked note, or a
    /// folder that holds a locked note, a protected attachment or a locked folder (its mark). They need an unlocked
    /// session.
    func touchesLockedItems(_ path: String) -> Bool {
        guard let item = root.item(at: path) else { return false }
        if item.isLocked { return true }
        guard item.isFolder else { return false }
        refreshLockedFolders()
        if lockedFolders.contains(where: {
            VaultPath.isDescendant($0, of: path) || VaultPath.isDescendant(path, of: $0)
        }) {
            return true
        }
        func holds(_ folder: TreeItem) -> Bool {
            folder.children.contains { $0.isLocked || $0.isProtectedAttachment || ($0.isFolder && holds($0)) }
        }
        return holds(item)
    }

    /// Whether renaming, moving or trashing `path` has to wait for the unlocking: it touches locked items and the
    /// session is locked. The window offers to unlock then.
    public func needsUnlock(toChange path: String) -> Bool {
        touchesLockedItems(path) && locks.currentSession == nil
    }
}

extension VaultSession {
    /// The protected attachments that only the locked notes at or under `path` use, and that lie outside it: they
    /// go to the trash with the notes, because nothing would ever offer them for deletion once the notes are gone (an
    /// encrypted attachment is never listed as unused). One that another note links to (read in memory, plain or
    /// locked), or whose users cannot all be read, stays. `nil` when the item holds locked notes and the session is
    /// locked (`session` is the one the caller checked before; the lock may have come since): nothing may go to the
    /// trash then, or the attachments would be left without an owner.
    func exclusiveProtectedAttachments(under path: String, session unlocked: LockSession?) async -> [String]? {
        guard let item = root.item(at: path) else { return [] }
        let vault = vault
        let leaving = (item.isFolder ? AttachmentProtection.notes(in: item) { _ in true } : [item])
        guard !leaving.filter(\.isLocked).isEmpty else { return [] }
        guard let unlocked else { return nil }
        return await OffMain.job {
            // Who else uses an attachment is decided from the whole vault, read now: the tree of the window leaves out
            // what could not be listed, and a note there might link to the attachment. When the vault cannot be read
            // as a whole, the attachments stay where they are.
            guard case .success(let tree) = Self.scanInventory(vault), let current = tree.item(at: path) else {
                return []
            }
            let leaving = current.isFolder ? AttachmentProtection.notes(in: current) { _ in true } : [current]
            let lockedLeaving = leaving.filter(\.isLocked)
            let used = AttachmentProtection.UsageContext(
                index: NoteLinkIndex(root: tree), tree: tree, vault: vault, session: unlocked)
            var wanted = Set<String>()
            for note in lockedLeaving {
                guard let text = AttachmentProtection.lockedText(vault, note.id, session: unlocked) else { return [] }
                let usage = AttachmentProtection.usage(by: text, of: note.id, in: used)
                guard usage.isComplete else { return [] }
                wanted.formUnion(usage.files)
            }
            wanted = wanted.filter {
                !VaultPath.isDescendant($0, of: path) && tree.item(at: $0)?.isProtectedAttachment == true
            }
            guard !wanted.isEmpty else { return [] }
            let own = leaving.map(\.id)
            // Every kind of user is looked at with the key: readable notes (their includes of protected files too, at
            // any depth), locked notes and diagram files. When one cannot be read, the attachments stay.
            let plain = AttachmentProtection.sharedNow(
                paths: Array(wanted), vault: vault, tree: tree, locking: own, session: unlocked)
            guard
                let locked = AttachmentProtection.stillReferenced(
                    vault: vault, tree: tree, releasing: own, session: unlocked),
                let diagrams = AttachmentProtection.diagramFilesUsing(
                    wanted, vault: vault, tree: tree, session: unlocked)
            else { return [] }
            return wanted.subtracting(plain).subtracting(locked).subtracting(diagrams).sorted()
        }.value
    }
}
