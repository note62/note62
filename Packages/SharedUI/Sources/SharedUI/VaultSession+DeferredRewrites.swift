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
    var session: LockSession
    var key: LockPublicKey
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
    /// locked notes (or folders): which of them link to the moved items is not known without decrypting them.
    func recordDeferredRewrites(_ moves: [(from: String, to: String)]) {
        guard !moves.isEmpty, lockedNoteCount > 0 || !markedFolders.isEmpty else { return }
        let rewrites = moves.map { LockJournalRecord.Rewrite(from: $0.from, to: $0.to) }
        let journal = lockJournal
        let time = journal.causalTime()
        let size = LockJournalRecord.maximumItems
        for start in stride(from: 0, to: rewrites.count, by: size) {
            let chunk = Array(rewrites[start..<min(start + size, rewrites.count)])
            guard let record = try? LockJournalRecord.rewrite(chunk, device: lockDeviceID, time: time),
                (try? journal.append(record)) != nil
            else {
                deferredRewriteIssues.append(
                    DeferredRewriteIssue(
                        path: chunk[0].from, line: 0, message: "The links in locked notes could not be kept for later.")
                )
                continue
            }
        }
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
    func unlockNotes(at paths: [String]) async throws -> FolderLockResult {
        let previous = deferredRewriteTask
        let work = Task { @MainActor [weak self] () -> Result<FolderLockResult, Error> in
            await previous?.value
            guard let self else { return .failure(NoteLockFailure.failed("the vault is closed")) }
            guard await self.runDeferredRewrites() else { return .failure(NoteLockFailure.linksNotUpdated) }
            do { return .success(try await self.unlockNotesNow(at: paths)) } catch { return .failure(error) }
        }
        deferredRewriteTask = Task { _ = await work.value }
        return try await work.value.get()
    }

    /// One pass. True when no record is left pending for this device (nothing to do, or all applied).
    private func runDeferredRewrites() async -> Bool {
        guard let unlocked = locks.currentSession else { return true }  // the callers that need the key check it
        guard !isStopped else { return false }
        // No rename or move is in the middle of its work while the records and the vault are read: the vault is
        // exactly the vault after the moves of the records.
        await refactorGate.acquire()
        defer { refactorGate.release() }
        let journal = lockJournal
        let device = lockDeviceID
        let records = journal.records().filter { $0.kind == .rewrite }
        let processed = journal.acknowledged(by: device)
        guard let first = records.firstIndex(where: { !processed.contains($0.id) }) else { return true }
        let pending = records[first...].filter { !processed.contains($0.id) }
        // Every record from the oldest pending one on: a note has to go through the moves in their order, those that
        // this device acknowledged before included (replaying them again changes nothing).
        let steps = records[first...].map { record in
            record.rewrites.map { DeferredLinkRewriter.Move(from: $0.from, to: $0.to) }
        }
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
                        vault: vault, aliases: aliases, steps: steps,
                        session: unlocked, key: key))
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
        func walk(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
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
        return (DeferredLinkRewriter(notes: notes, files: files), locked)
    }

    /// Goes through the locked notes: decrypts, replays the moves, encrypts again what changed. A note that changed
    /// meanwhile (a synchronization, another window) is left as it is and the pass is incomplete.
    nonisolated static func replayRewrites(_ job: DeferredRewriteJob) -> DeferredRewriteOutcome {
        let (vault, session, key) = (job.vault, job.session, job.key)
        var outcome = DeferredRewriteOutcome()
        // The notes come from the whole inventory: a folder that cannot be listed leaves its locked notes out, and
        // the records must not be acknowledged then (the notes would never be fixed).
        guard case .success(let tree) = scanInventory(job.vault) else {
            outcome.incomplete = true
            return outcome
        }
        let snapshot = linkSnapshotForRewrites(tree, aliases: job.aliases)
        for path in snapshot.locked {
            guard let url = try? vault.url(for: path) else { continue }
            guard FileManager.default.fileExists(atPath: url.path) else { continue }  // gone since the tree was read
            guard let data = try? Data(contentsOf: url), let plain = try? session.decrypt(data),
                let text = NoteText.decode(plain)
            else {
                outcome.incomplete = true
                continue
            }
            let plainPath = String(path.dropLast(Vault.lockedSuffix.count))
            let result = snapshot.rewriter.rewrite(text, at: plainPath, steps: job.steps)
            if !result.isComplete { outcome.incomplete = true }
            for issue in result.issues {
                outcome.issues.append(DeferredRewriteIssue(path: path, line: issue.line, message: issue.message))
            }
            guard result.text != text else { continue }
            do {
                let encrypted = try LockedFile.encrypt(NoteText.stored(result.text, like: plain), to: key)
                // The note is replaced only if it is still the one that was read.
                guard let again = try? Data(contentsOf: url), again == data else {
                    outcome.incomplete = true
                    continue
                }
                try encrypted.write(to: url, options: .atomic)
                outcome.changed.append(path)
            } catch {
                outcome.incomplete = true
            }
        }
        return outcome
    }
}
