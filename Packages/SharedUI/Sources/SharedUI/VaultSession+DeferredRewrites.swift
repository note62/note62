import Foundation
import IndexKit
import LockKit
import VaultKit

// Deferred link rewrites of locked notes (docs/16, "Přejmenování a přesun jiných poznámek").
//
// The index does not know the links inside locked notes and a rename never decrypts them. A rename or a move writes
// a `rewrite` record to the lock journal instead (paths only, never text); the journal is synchronized, so every
// device sees it. When the notes are unlocked (the key is in memory), the moves of the records that this device has
// not processed yet are replayed on the text of every locked note, and the note is encrypted again. The replay is
// idempotent (`DeferredLinkRewriter`), so a note that has a record applied already (by another device, an earlier
// run that stopped before it acknowledged) is not changed a second time. The device acknowledges the records when
// every note was handled; until then they stay and the next unlock tries again.
//
// What a link to another item with the same name means (`[[B]]` after `A` became `B` while `folder/B` exists) is not
// told by the text, so the progress is kept per note: for each record and note, a stamp (hashes of the encrypted file
// before and after the record was applied) in the acknowledgement file of the device, which is synchronized. A record
// is applied once to the original text of a note, in order; the stamp is written before the note is replaced, so a
// pass that stopped anywhere (and another device that got the note rewritten) tells applied from not applied by the
// hash of the file. A link that would resolve elsewhere after a move is then written so that it keeps its target.

/// A link in a locked note that could not be fixed after an item was renamed or moved.
public struct DeferredRewriteIssue: Sendable, Equatable {
    /// The locked note (`Note.md.n62lock`).
    public let path: String
    /// 1-based line, 0 when the whole note is meant.
    public let line: Int
    public let message: String
}

/// What a pass over the locked notes needs.
struct DeferredRewriteJob: Sendable {
    var vault: Vault
    /// The aliases of the notes by their plain paths (the index knows them, the pass does not read plain notes).
    var aliases: [String: [String]]
    var steps: [[DeferredLinkRewriter.Move]]
    /// The ids of the records of the steps.
    var stepIDs: [String]
    /// What the devices recorded about the records already applied to the notes.
    var progress: [String: [String: [LockRewriteStamp]]]
    var journal: LockJournalStorage
    var device: String
    var session: LockSession
    var key: LockPublicKey
    /// Called after each locked note is done with (tests: what happens to it while the pass goes on).
    var afterNote: (@Sendable (_ path: String) -> Void)?
}

/// What one pass over the locked notes did.
struct DeferredRewriteOutcome: Sendable {
    var changed: [String] = []
    var issues: [DeferredRewriteIssue] = []
    /// A note could not be read, decrypted or written: the records are not acknowledged, the next unlock tries again.
    var incomplete = false
}

/// A lock that is taken in turn, for the code that must not run at the same time on the main actor across suspension
/// points.
@MainActor
final class AsyncGate {
    private struct Entry {
        weak var gate: AsyncGate?
    }

    private static var registry: [String: Entry] = [:]

    /// The gate of the vault, shared by all its windows (they run in one process); it lives as long as one holds it.
    static func shared(for vault: Vault) -> AsyncGate {
        let key = vault.rootURL.standardizedFileURL.path
        if let gate = registry[key]?.gate { return gate }
        registry = registry.filter { $0.value.gate != nil }
        let gate = AsyncGate()
        registry[key] = Entry(gate: gate)
        return gate
    }

    /// How many permanent unlockings ran in the vault: a rename planned before one is planned without the note.
    var unprotections = 0
    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isHeld {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Hands the gate to the longest waiting caller, if any.
    func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

extension VaultSession {
    // MARK: - Writing the record

    /// Keeps the moves of a rename or a move for the locked notes that link to them. Written whenever the vault has
    /// lock keys (or locked notes or folders in the tree): which locked notes link to the moved items is not known
    /// without decrypting them, and the shown tree is no proof that there are none (an unreadable folder is left out).
    /// False when a record could not be written: the records written for the same moves are removed again, and the
    /// caller turns the moves back (a move without its record would leave the links of the locked notes stale).
    func recordDeferredRewrites(_ moves: [(from: String, to: String)]) -> Bool {
        guard !moves.isEmpty, locks.state != .notConfigured || lockedNoteCount > 0 || !markedFolders.isEmpty else {
            return true
        }
        let rewrites = moves.map { LockJournalRecord.Rewrite(from: $0.from, to: $0.to) }
        let journal = lockJournal
        let time = journal.causalTime()
        let size = LockJournalRecord.maximumItems
        var written: [LockJournalRecord] = []
        for start in stride(from: 0, to: rewrites.count, by: size) {
            let chunk = Array(rewrites[start..<min(start + size, rewrites.count)])
            guard let record = try? LockJournalRecord.rewrite(chunk, device: lockDeviceID, time: time),
                (try? journal.append(record)) != nil
            else {
                for record in written { journal.discard(record) }
                return false
            }
            written.append(record)
        }
        return true
    }

    // MARK: - Applying the records

    /// Replays the pending `rewrite` records on the locked notes. Needs the key; does nothing without it. Runs one
    /// after another, so a second call waits for the first. Returns false when records are still pending after the
    /// pass (a folder cannot be read, a note cannot be decrypted, a replay is not safe).
    @discardableResult
    public func applyDeferredRewrites() async -> Bool {
        let previous = deferredRewriteTask
        let task = Task { @MainActor [weak self] () -> Bool in
            await previous?.value
            return await self?.runDeferredRewrites() ?? false
        }
        deferredRewriteTask = Task { _ = await task.value }
        return await task.value
    }

    /// Unlocks for good after the rewrites that run (or are queued) are done: the pass would find the plain note
    /// instead of the encrypted one, skip it and acknowledge the records, and its links would never be fixed. When the
    /// pending rewrites cannot be applied (the pass is incomplete), the notes stay locked and the error says so.
    /// `folder` is a locked folder whose mark is removed before the conversion (an unlock of the whole folder).
    func unlockNotes(at paths: [String], unmarking folder: String? = nil) async throws -> FolderLockResult {
        let previous = deferredRewriteTask
        let work = Task { @MainActor [weak self] () -> Result<FolderLockResult, Error> in
            await previous?.value
            guard let self else { return .failure(NoteLockFailure.failed("the vault is closed")) }
            // The gate is held from the check of the records to the end of the conversion: a rename that started
            // meanwhile would record a move for a note that is still encrypted, and nothing would ever apply it.
            // Nothing below takes the gate (a rename waits for this task, not the other way round).
            await self.refactorGate.acquire()
            defer { self.refactorGate.release() }
            guard await self.runDeferredRewritesHoldingGate() else {
                return .failure(NoteLockFailure.linksNotUpdated)
            }
            if let folder {
                do { try LockedFolderStorage(vaultRoot: self.vault.rootURL).unmark(folder) } catch {
                    return .failure(NoteLockFailure.failed("the mark of the locked folder cannot be removed"))
                }
                self.refreshLockedFolders()
            }
            await self.beforeUnlockConversion?()
            // Counted before the conversion (it may fail half way, with some notes plain already) and again after it:
            // a plan made while it ran still has the notes that are plain now as encrypted ones.
            self.refactorGate.unprotections += 1
            defer { self.refactorGate.unprotections += 1 }
            await self.duringUnlockConversion?()
            do { return .success(try await self.unlockNotesNow(at: paths)) } catch { return .failure(error) }
        }
        deferredRewriteTask = Task { _ = await work.value }
        return try await work.value.get()
    }

    /// One pass. True when no record is left pending for this device (nothing to do, or all applied).
    private func runDeferredRewrites() async -> Bool {
        guard !isStopped else { return false }
        // No rename or move is in the middle of its work while the records and the vault are read: the vault is
        // exactly the vault after the moves of the records.
        await refactorGate.acquire()
        defer { refactorGate.release() }
        return await runDeferredRewritesHoldingGate()
    }

    /// The pass itself; the caller holds `refactorGate`.
    private func runDeferredRewritesHoldingGate() async -> Bool {
        guard let unlocked = locks.currentSession else { return true }  // the callers that need the key check it
        guard !isStopped else { return false }
        let journal = lockJournal
        let device = lockDeviceID
        // A record that cannot be read is not a record that is not there: the pass is incomplete then.
        guard let all = journal.recordsIfComplete() else { return false }
        let records = all.filter { $0.kind == .rewrite }
        let processed = journal.acknowledged(by: device)
        guard !records.isEmpty else { return true }
        // Every record the journal keeps, acknowledged ones included, in their order: a locked note that arrived after
        // this device acknowledged a record (from a device that was offline) has no stamp for it and needs it before
        // the later ones. The stamps tell which records a note has; a note that has them all is only hashed.
        let pending = records.filter { !processed.contains($0.id) }
        let steps = records.map { record in
            record.rewrites.map { DeferredLinkRewriter.Move(from: $0.from, to: $0.to) }
        }
        let stepIDs = records.map(\.id)
        let progress = journal.rewriteProgress()
        let key = unlocked.encryptionKey
        guard key.suite.isSupportedHere else { return false }
        let aliases = Dictionary(
            indexedNotes.map { (VaultPath.normalized($0.path), Self.aliases(inFrontmatter: $0.frontmatterJSON)) },
            uniquingKeysWith: { _, last in last })
        let vault = vault
        let outcome = await runningTransition {
            await OffMain.job {
                Self.replayRewrites(
                    DeferredRewriteJob(
                        vault: vault, aliases: aliases, steps: steps, stepIDs: stepIDs, progress: progress,
                        journal: journal, device: device, session: unlocked, key: key))
            }.value
        }
        deferredRewriteIssues = outcome.issues
        var applied = !outcome.incomplete
        if applied {
            applied = (try? journal.acknowledge(Set(pending.map(\.id)), device: device)) != nil
            _ = try? journal.prune()
        }
        if !outcome.changed.isEmpty { await handle(outcome.changed.map { .changed($0) }) }
        return applied
    }

    /// The vault as it is now, as the links see it, and the locked notes to go through. A locked note is a note of
    /// its plain name (`Note.md`), a protected attachment a file of its plain name.
    private nonisolated static func linkSnapshotForRewrites(
        _ root: TreeItem, aliases: [String: [String]]
    ) -> (rewriter: DeferredLinkRewriter, locked: [String]) {
        var notes: [DeferredLinkRewriter.Note] = []
        var files: [String] = []
        var locked: [String] = []
        var folders: [String] = []
        func walk(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
                    folders.append(child.id)
                    walk(child)
                } else if child.kind == .note {
                    let plain = child.isLocked ? String(child.id.dropLast(Vault.lockedSuffix.count)) : child.id
                    notes.append(.init(path: plain, aliases: aliases[VaultPath.normalized(plain)] ?? []))
                    if child.isLocked { locked.append(child.id) }
                } else if child.isAttachment {
                    files.append(LockedAttachment.plainPath(of: child.id) ?? child.id)
                }
            }
        }
        walk(root)
        return (DeferredLinkRewriter(notes: notes, files: files, folders: folders), locked)
    }

    /// Goes through the locked notes: decrypts, replays the moves, encrypts again what changed. A note that changed
    /// meanwhile (a synchronization, another window) is left as it is and the pass is incomplete.
    nonisolated static func replayRewrites(_ job: DeferredRewriteJob) -> DeferredRewriteOutcome {
        var job = job
        let (vault, session, key) = (job.vault, job.session, job.key)
        var outcome = DeferredRewriteOutcome()
        // The notes come from the whole inventory: a folder that cannot be listed leaves its locked notes out, and
        // the records must not be acknowledged then (the notes would never be fixed).
        guard case .success(let tree) = scanInventory(job.vault) else {
            outcome.incomplete = true
            return outcome
        }
        let snapshot = linkSnapshotForRewrites(tree, aliases: job.aliases)
        var visited: [String: [String: LockRewriteStamp]] = [:]
        for path in snapshot.locked {
            defer { job.afterNote?(path) }
            guard let url = try? vault.url(for: path) else { continue }
            guard FileManager.default.fileExists(atPath: url.path) else { continue }  // gone since the tree was read
            guard let data = try? Data(contentsOf: url) else {
                outcome.incomplete = true
                continue
            }
            // The records that are in this note already (a pass that stopped, another device) are not replayed.
            let hash = LockRewriteStamp.hash(of: data)
            var applied = job.appliedSteps(of: path, hash: hash)
            if applied.count < job.stepIDs.count {
                // A note created or saved after the progress was read (another window) writes its stamps before the
                // file, so they are on disk now: read again before its links are taken for original ones.
                job.progress = job.journal.rewriteProgress()
                applied = job.appliedSteps(of: path, hash: hash)
            }
            if applied.count == job.stepIDs.count { continue }
            guard let plain = try? session.decrypt(data), let text = NoteText.decode(plain) else {
                outcome.incomplete = true
                continue
            }
            let plainPath = String(path.dropLast(Vault.lockedSuffix.count))
            let pending = job.stepIDs.indices.filter { !applied.contains($0) }.map { job.stepIDs[$0] }
            let result = snapshot.rewriter.rewrite(text, at: plainPath, steps: job.steps, appliedSteps: applied)
            if !result.isComplete { outcome.incomplete = true }
            for issue in result.issues {
                outcome.issues.append(DeferredRewriteIssue(path: path, line: issue.line, message: issue.message))
            }
            guard result.isComplete else { continue }
            let write = NoteWrite(url: url, data: data, hash: hash, pending: pending, path: path)
            guard result.text != text else {
                // Looked at, nothing to change: kept, so a link written later is not mistaken for an original one.
                if !stampUnchanged(write, job: job, visited: &visited) { outcome.incomplete = true }
                continue
            }
            let newPlain = NoteText.stored(result.text, like: plain)
            if replaceNote(write, with: newPlain, job: job, visited: &visited) {
                outcome.changed.append(path)
            } else {
                outcome.incomplete = true
            }
        }
        if !flushProgress(&visited, job: job) { outcome.incomplete = true }
        return outcome
    }

    /// A locked note that is about to get new text.
    private struct NoteWrite {
        var url: URL
        /// The encrypted file as it was read, and its hash.
        var data: Data
        var hash: String
        /// The records the write applies, and the note.
        var pending: [String]
        var path: String
    }

    /// Writes the progress that is held (see `NoteWrite`) and forgets it.
    private nonisolated static func flushProgress(
        _ visited: inout [String: [String: LockRewriteStamp]], job: DeferredRewriteJob
    ) -> Bool {
        guard !visited.isEmpty else { return true }
        guard (try? job.journal.recordRewriteProgress(visited, device: job.device)) != nil else { return false }
        visited = [:]
        return true
    }

    /// Stamps a note that the records did not change, but only if it is still the file that was looked at: the stamp
    /// names that file, and is written at once under the lock of editor saves, so a save after it carries it to the
    /// saved version and a save before it is seen (the note is left to the next pass). Held back until the end of the
    /// pass, a save in between could not carry it and the next pass would replay the records on the saved text.
    private nonisolated static func stampUnchanged(
        _ note: NoteWrite, job: DeferredRewriteJob, visited: inout [String: [String: LockRewriteStamp]]
    ) -> Bool {
        LockedNoteWrites.serialized {
            guard let again = try? Data(contentsOf: note.url), again == note.data else { return false }
            let stamp = LockRewriteStamp(before: note.hash, after: note.hash)
            for id in note.pending { visited[id, default: [:]][note.path] = stamp }
            return flushProgress(&visited, job: job)
        }
    }

    /// Encrypts the new text and replaces the note, but only if it is still the one that was read. The stamp is
    /// written first: a stop between the two steps leaves a file that still has the hash `before`, and the stamps of the
    /// records applied earlier (carried over to the new file) still vouch for it. True when the note
    /// was written, false when it was not and must be tried again.
    private nonisolated static func replaceNote(
        _ note: NoteWrite, with plain: Data, job: DeferredRewriteJob,
        visited: inout [String: [String: LockRewriteStamp]]
    ) -> Bool {
        do {
            let encrypted = try LockedFile.encrypt(plain, to: job.key)
            // Check and replacement under the lock of editor saves: a save in between leaves the note to the next pass.
            return try LockedNoteWrites.serialized {
                guard let again = try? Data(contentsOf: note.url), again == note.data else { return false }
                let newHash = LockRewriteStamp.hash(of: encrypted)
                // The records that the note has already stay in it (their stamps would point at the replaced file).
                for (id, notes) in job.journal.carriedRewriteProgress(from: note.hash, to: newHash) {
                    for (path, stamp) in notes { visited[id, default: [:]][path] = stamp }
                }
                let stamp = LockRewriteStamp(before: note.hash, after: newHash)
                for id in note.pending { visited[id, default: [:]][note.path] = stamp }
                guard flushProgress(&visited, job: job) else { return false }
                try encrypted.write(to: note.url, options: .atomic)
                return true
            }
        } catch {
            return false
        }
    }
}
