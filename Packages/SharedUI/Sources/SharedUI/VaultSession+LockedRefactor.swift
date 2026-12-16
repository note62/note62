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

    private struct Decrypted {
        let url: URL
        let plain: Data
        let text: String
    }

    private func decrypted(_ path: String) throws -> Decrypted {
        let url = try vault.url(for: path + Vault.lockedSuffix)
        // A regular file only, never a link or a folder (as the editor reads a locked note).
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw VaultError.invalidPath(path) }
        let plain = try session.decrypt(try Data(contentsOf: url))
        guard let text = NoteText.decode(plain) else { throw VaultError.notUTF8(path) }
        return Decrypted(url: url, plain: plain, text: text)
    }

    func read(_ path: String) throws -> (text: String, hasBOM: Bool) {
        let note = try decrypted(path)
        return (note.text, note.plain.starts(with: Self.bom))
    }

    func replace(_ path: String, with text: String, bom: Bool, ifUnchangedFrom expected: String) throws {
        let note = try decrypted(path)
        guard NoteText.normalized(note.text) == NoteText.normalized(expected) else { throw VaultError.conflict(path) }
        let plain = Data((bom ? Self.bom : []) + Array(text.utf8))
        let encrypted = try LockedFile.encrypt(plain, to: key)
        // Refused while this note is being locked, or restored from the journal of the transitions (the gate of the vault).
        try vault.lockGate.write(to: path) { try encrypted.write(to: note.url, options: .atomic) }
    }
}

extension VaultSession {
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
        let (tree, vault) = (root, vault)
        let leaving = item.isFolder ? AttachmentProtection.notes(in: item) { _ in true } : [item]
        let lockedLeaving = leaving.filter(\.isLocked)
        guard !lockedLeaving.isEmpty else { return [] }
        guard let unlocked else { return nil }
        return await OffMain.job {
            let used = AttachmentProtection.UsageContext(
                index: NoteLinkIndex(root: tree), tree: tree, vault: vault, session: unlocked)
            var wanted = Set<String>()
            for note in lockedLeaving {
                guard let text = AttachmentProtection.lockedText(vault, note.id, session: unlocked) else { return [] }
                wanted.formUnion(AttachmentProtection.filesUsed(by: text, of: note.id, in: used))
            }
            wanted = wanted.filter {
                !VaultPath.isDescendant($0, of: path) && tree.item(at: $0)?.isProtectedAttachment == true
            }
            guard !wanted.isEmpty else { return [] }
            let own = leaving.map(\.id)
            let plain = AttachmentProtection.sharedNow(paths: Array(wanted), vault: vault, tree: tree, locking: own)
            guard
                let locked = AttachmentProtection.stillReferenced(
                    vault: vault, tree: tree, releasing: own, session: unlocked)
            else { return [] }
            return wanted.subtracting(plain).subtracting(locked).sorted()
        }.value
    }
}
