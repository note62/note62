import Foundation
import IndexKit
import LockKit
import VaultKit

// Writing a new entry of a journal (ADR 0015). It works also while a protected journal is locked: the public key is
// enough, and nothing here decrypts anything.

extension VaultSession {
    /// What was written for a new entry.
    struct NewJournalEntry: Sendable {
        var path: String
        /// The bytes of the file (encrypted in a protected journal); `nil` when they are not known any more.
        var data: Data?
        /// The stable ID of the note.
        let id: UUID
    }

    /// Writes a new entry of `date` with the next free name of that day. In a protected journal it is encrypted with
    /// the public key, so it can be locked; without the keys nothing is written.
    func createJournalEntry(in journal: String, on date: JournalDate, text: String) async throws -> NewJournalEntry {
        guard busyError(for: journal) == nil else { throw JournalError.busy }
        guard let key = keyForNewNote(in: journal) else { throw JournalError.keysUnavailable }
        let vault = vault
        let id = UUID()
        var entry: NewJournalEntry
        do {
            entry = try await OffMain.job {
                let data = try Self.journalEntryData(text, id: id, key: key)
                // Entries in subfolders count too, so the numbers of a day tell their order.
                var taken = try Self.entries(of: journal, in: vault).map(\.name.fileName)
                for _ in 0..<1000 {
                    let name = JournalEntryName.new(on: date, among: taken, isProtected: key != nil)
                    let path = VaultPath.join(journal, name)
                    // Right before the write, which would make a folder that has moved or gone again.
                    guard Self.isFolder(journal, in: vault),
                        JournalStore(vault: vault).settings(of: journal) != nil
                    else { throw JournalError.notFound(journal) }
                    do {
                        try vault.createFile(data, at: path)
                        return NewJournalEntry(path: path, data: data, id: id)
                    } catch VaultError.alreadyExists {
                        // Another window or a synchronization was first.
                        taken.append(name)
                    }
                }
                throw JournalError.alreadyExists(journal)
            }.value
        } catch {
            throw JournalError(error)
        }
        await handle([.changed(entry.path)])
        guard key == nil else { return entry }
        // The journal may have become protected while the entry was written: it is encrypted like a note that was
        // moved into a protected folder.
        let autoLock = await lockMovedNotes([(from: "", to: entry.path)])
        if !autoLock.failed.isEmpty { unprotectedMovedNotes = autoLock.failed }
        if autoLock.locked > 0 {
            entry.path += Vault.lockedSuffix
            entry.data = nil
        }
        return entry
    }

    nonisolated private static func journalEntryData(_ text: String, id: UUID, key: LockPublicKey?) throws -> Data {
        let plain = Data(NoteText.normalized(StableNoteID.newNote(text, id: id)).utf8)
        return try key.map { try LockedFile.encrypt(plain, to: $0) } ?? plain
    }

    /// Writes `text` into an entry, only while its file is as this session wrote it.
    func writeJournalEntry(_ entry: NewJournalEntry, text: String) async throws -> NewJournalEntry {
        guard busyError(for: entry.path) == nil else { throw JournalError.busy }
        guard let key = keyForNewNote(in: VaultPath.parent(of: entry.path)) else {
            throw JournalError.keysUnavailable
        }
        // An entry that was protected meanwhile has another name and other bytes.
        guard let old = entry.data, (key != nil) == isLockedPath(entry.path), !isBeingWritten(entry.path) else {
            throw JournalError.entryChanged
        }
        let vault = vault
        var written = entry
        do {
            written.data = try await OffMain.job {
                let data = try Self.journalEntryData(text, id: entry.id, key: key)
                try vault.replaceFile(data, at: entry.path, ifBytesUnchangedFrom: old)
                return data
            }.value
        } catch VaultError.conflict {
            throw JournalError.entryChanged
        } catch {
            throw JournalError(error)
        }
        await handle([.changed(entry.path)])
        return written
    }

    /// Whether an editor of any window holds text of the note that is not in its file.
    private func isBeingWritten(_ path: String) -> Bool {
        let key = VaultPath.normalized(path)
        return ([self] + siblingSessions()).contains { window in
            let notes = window.unsavedClosedNotes + (window.openNote.map { [$0] } ?? [])
            return notes.contains { VaultPath.normalized($0.path) == key && $0.isDirty }
        }
    }

    /// Removes an entry in which nothing was written since it was made: its file still has the same bytes and no
    /// window shows it or holds unsaved text of it. Returns whether it is gone. `beforeRemoval` runs right before the
    /// file goes (tests).
    func removeUntouchedJournalEntry(
        _ entry: NewJournalEntry, beforeRemoval: @MainActor () -> Void = {}
    ) async -> Bool {
        let windows = [self] + siblingSessions()
        // A window that is still reading the entry counts too.
        guard let data = entry.data, !isBeingWritten(entry.path), !isHeldByMove(entry.path),
            !windows.contains(where: { $0.note.path == entry.path }),
            Self.editors(ofVault: vault.id, at: entry.path).isEmpty
        else { return false }
        // Until it is gone and the windows know it, nothing opens the entry (like ``trashItem(_:)``).
        let key = VaultPath.normalized(entry.path)
        for window in windows { window.items.beingTrashed.insert(key) }
        defer { for window in windows { window.items.beingTrashed.remove(key) } }
        beforeRemoval()
        return await removeFile(entry.path, ifItHolds: data)
    }

    /// Removes a file that was just made, unless something else is in it now.
    @discardableResult
    func removeFile(_ path: String, ifItHolds data: Data) async -> Bool {
        let vault = vault
        let removed = await OffMain.job { Self.remove(path, ifItHolds: data, in: vault) }.value
        if removed { await handle([.changed(path)]) }
        return removed
    }

    /// Another window or a synchronization may write the file at any moment, so it is taken out of the journal in one
    /// step first, and what was really taken is compared: something else goes back (or stays in the trash when its
    /// place was taken meanwhile), so nothing written is ever deleted.
    nonisolated static func remove(_ path: String, ifItHolds data: Data, in vault: Vault) -> Bool {
        let holds = { (path: String) in
            (try? Data(contentsOf: vault.rootURL.appendingPathComponent(path))) == data
        }
        guard holds(path), let taken = try? vault.moveToTrash(path) else { return false }
        guard holds(taken) else {
            try? vault.restoreFromTrash(taken, to: path)
            return false
        }
        unlink(vault.rootURL.appendingPathComponent(taken).path)
        return true
    }
}
