import Foundation
import LockKit
import VaultKit

/// What the engine needs to follow the lock transitions of other devices (`docs/16-zamcene-poznamky.md`, "Žurnál
/// přechodů"). Without it the lock journal is not synchronized and nothing here runs.
public struct SyncLockSupport: Sendable {
    /// The id of this device in the journal (`[A-Za-z0-9_-]`, at most 64 characters).
    public var deviceID: String
    /// Encrypts content for the locked notes of the vault (needs only the public key), `nil` when the keys cannot
    /// be read.
    public var encrypt: @Sendable (Data) -> Data?
    /// Whether this device has the key file of `kid` (the key that locked a file), asked every time (the key files
    /// are synchronized first, so a file that arrived in this run counts). A readable file is removed only when its
    /// encrypted twin is one this device can open: a device without the key would lose the content for good.
    public var hasKey: @Sendable (_ kid: String) -> Bool

    public init(
        deviceID: String, encrypt: @escaping @Sendable (Data) -> Data?,
        hasKey: @escaping @Sendable (_ kid: String) -> Bool = { _ in false }
    ) {
        self.deviceID = deviceID
        self.encrypt = encrypt
        self.hasKey = hasKey
    }
}

extension SyncEngine {
    /// Transferred and applied before any other path is compared, so a lock on another device is not taken for a
    /// deletion of `X.md` and a new file `X.md.n62lock`: the readable file would go to the vault trash and the
    /// history, and a change made meanwhile would turn into a readable conflict copy.
    ///
    /// The order of the steps (docs/16): (1) the lock state, that is `locked.json`, `lock-keys/` and
    /// `locked-folders/`, so the keys are here before a transition needs one; (2) the journal records and the
    /// acknowledgements; (3) the transitions of the other devices; the ordinary comparison of the other paths comes
    /// after that. A step that fails is reported and does not stop the run, but nothing is removed or uploaded
    /// readable without a key (`SyncLockSupport.hasKey`), and what a missing record could describe waits.
    func processLockJournal() async throws {
        guard let lock, options.replaysLockTransitions else { return }
        for path in order where LockStatePaths.isStateFile(path) { try await processJournalFile(path) }
        let journal = order.filter { LockJournalPaths.isJournalFile($0) }
        for path in journal { try await processJournalFile(path) }
        // What could not be downloaded this run stays queued; what arrived (or is gone from the server) leaves.
        state.lockRetry = state.lockRetry.filter { unfetchedLockFiles.contains($0) }.sorted()
        if unfetchedLockFiles.contains(where: { LockJournalPaths.isJournalFile($0) && !LockJournalPaths.isAck($0) }) {
            holdTransitionCandidates()
        }
        // The backups of files erased earlier are kept for a limited time only.
        try? await local.removeErasedCopies(olderThan: Date(timeIntervalSince1970: clock() - Self.erasedCopyRetention))

        var records: [LockJournalRecord] = []
        var seenAt: [String: Double] = [:]  // when this device first had the record file
        for path in journal where !LockJournalPaths.isAck(path) {
            guard let data = try? await local.read(path), let record = LockJournalRecord.decode(data, at: path) else {
                continue
            }
            seenAt[record.id] = (try? await local.stat(path))?.modified
            records.append(record)
        }
        records.sort { ($0.time, $0.id) < ($1.time, $1.id) }
        let known = Set(records.map(\.id))
        let cancelled = Self.cancelledItems(in: records)
        let unlocks = Self.latestUnlocks(in: records, cancelled: cancelled, seenAt: seenAt, now: clock())

        let ackPath = LockJournalAcks.path(device: lock.deviceID)
        var seen = Set<String>()
        if (try? await local.stat(ackPath)) != nil, let data = try? await local.read(ackPath) {
            seen = LockJournalAcks.processed(in: data, device: lock.deviceID)
        }
        var processed = Set<String>()
        try await applyLockedSources(in: records, cancelled: cancelled, unlocks: unlocks, support: lock)
        for record in records where record.device != lock.deviceID {
            // Applied once: a record this device has acknowledged is not looked at again.
            guard !seen.contains(record.id) else { continue }
            guard record.kind == .transition else {
                if record.kind == .cancel { processed.insert(record.id) }
                continue
            }
            // The time of a record is another device's clock: a date in the future must not hold a file for ever,
            // so it counts from the moment this device first had the record file.
            let counted = min(record.time.timeIntervalSince1970, seenAt[record.id] ?? clock())
            let recent = clock() - counted < Self.lockWaitWindow
            var complete = true
            if record.direction == .lock {
                complete = try await applyLockItems(
                    of: record, cancelled: cancelled, unlocks: unlocks, recent: recent, support: lock)
            }
            // An unlock needs nothing here: the encrypted file that goes away holds no readable content.
            if complete { processed.insert(record.id) }
        }
        try await acknowledge(processed, known: known, support: lock)
    }

    /// The items of a lock of another device, applied here. `false` when one has to wait (the record stays
    /// unacknowledged).
    private func applyLockItems(
        of record: LockJournalRecord, cancelled: Set<String>, unlocks: [String: UnlockMark], recent: Bool,
        support: SyncLockSupport
    ) async throws -> Bool {
        var complete = true
        for item in record.items where item.mode == .inPlace {
            guard !cancelled.contains(Self.cancelKey(record.id, item.from)) else { continue }
            // A later unlock of the same note that has finished makes this lock history: it must not hold the
            // (ordinary, readable again) note.
            let unlock = unlocks[VaultPath.normalized(item.to)]
            if isSuperseded(item, by: unlock, after: record) { continue }
            // A newer unlock that is under way (the readable replacement may already be on the server, the
            // encrypted file not yet gone): nothing is applied or removed until it is settled.
            if isUnlockUnderWay(item, by: unlock, after: record) {
                holdLocalFile(VaultPath.normalized(item.from))
                complete = false
                continue
            }
            if try await applyLock(item, of: record, recent: recent, support: support) == false { complete = false }
        }
        return complete
    }

    /// The items (`record id` and `from`) that a `cancel` record withdraws.
    private static func cancelledItems(in records: [LockJournalRecord]) -> Set<String> {
        var result = Set<String>()
        for cancel in records where cancel.kind == .cancel {
            for item in cancel.items { result.insert(cancelKey(cancel.cancels, item.from)) }
        }
        return result
    }

    /// The locks that are done here (by this device, or by another one that this device already applied): the
    /// readable file is gone here, and a version another device uploads meanwhile or later must not come back
    /// readable next to the encrypted file. A later unlock of the note ends the lock; a file that exists here again
    /// is never touched (`applyOwnLock` needs the readable file to be absent).
    private func applyLockedSources(
        in records: [LockJournalRecord], cancelled: Set<String>, unlocks: [String: UnlockMark],
        support: SyncLockSupport
    ) async throws {
        for record in records where record.kind == .transition && record.direction == .lock {
            for item in record.items where item.mode == .inPlace {
                guard !cancelled.contains(Self.cancelKey(record.id, item.from)) else { continue }
                // A newer unlock ends the lock only when it has finished (the readable file is on the server and
                // the encrypted one is gone): a failed or interrupted one leaves the note protected, and the record
                // alone proves nothing.
                let unlock = unlocks[VaultPath.normalized(item.to)]
                if isSuperseded(item, by: unlock, after: record) { continue }
                // An unlock of this device that finished here: its readable file is the note now and goes to the
                // server by the ordinary comparison (with the removal of the encrypted one); nothing is held for it.
                if isFinishedHere(item, by: unlock, after: record, device: support.deviceID) { continue }
                // An unlock that is under way: the readable file on the server is its replacement, not a late upload
                // of the lock. It is neither downloaded, nor kept as a conflict, nor deleted from the server.
                if isUnlockUnderWay(item, by: unlock, after: record) {
                    holdLocalFile(VaultPath.normalized(item.from))
                    continue
                }
                if record.device == support.deviceID { await sealOwnLock(item, of: record, support: support) }
                try await applyOwnLock(item, of: record, support: support)
            }
        }
    }

    /// The newest in-place unlock of a path: when and by which record, and since when this device has the record.
    struct UnlockMark {
        var time: Date
        var id: String
        /// The device that wrote the unlock record.
        var device: String
        /// Seconds since 1970 at which this device first had the record file (or now).
        var seen: Double
        /// A lock of the note that is newer than this unlock and not withdrawn: the unlock is history, it is not
        /// going on.
        var relocked = false
    }

    /// The newest in-place unlock per encrypted path (`X.n62lock`), not withdrawn.
    private static func latestUnlocks(
        in records: [LockJournalRecord], cancelled: Set<String>, seenAt: [String: Double], now: Double
    ) -> [String: UnlockMark] {
        var result: [String: UnlockMark] = [:]
        for record in records where record.kind == .transition && record.direction == .unlock {
            for item in record.items where item.mode == .inPlace {
                guard !cancelled.contains(cancelKey(record.id, item.from)) else { continue }
                let key = VaultPath.normalized(item.from)
                if let known = result[key], (known.time, known.id) >= (record.time, record.id) { continue }
                result[key] = UnlockMark(
                    time: record.time, id: record.id, device: record.device, seen: seenAt[record.id] ?? now)
            }
        }
        for record in records where record.kind == .transition && record.direction == .lock {
            for item in record.items where item.mode == .inPlace {
                guard !cancelled.contains(cancelKey(record.id, item.from)),
                    let mark = result[VaultPath.normalized(item.to)], (record.time, record.id) > (mark.time, mark.id)
                else { continue }
                result[VaultPath.normalized(item.to)]?.relocked = true
            }
        }
        return result
    }

    /// A lock followed by a finished unlock of the same note (the readable file is on the server, the encrypted
    /// twin is gone): nothing is left to apply, and nothing to hold.
    private func isSuperseded(
        _ item: LockJournalRecord.Item, by unlock: UnlockMark?, after record: LockJournalRecord
    ) -> Bool {
        guard let unlock, (unlock.time, unlock.id) > (record.time, record.id) else { return false }
        let from = VaultPath.normalized(item.from)
        guard case .present = initialRemote(from), case .absent = initialRemote(VaultPath.normalized(item.to)) else {
            return false
        }
        return true
    }

    /// A newer unlock that this device wrote and finished: the readable file is here and the encrypted one is not.
    private func isFinishedHere(
        _ item: LockJournalRecord.Item, by unlock: UnlockMark?, after record: LockJournalRecord, device: String
    ) -> Bool {
        guard let unlock, unlock.device == device, !unlock.relocked, (unlock.time, unlock.id) > (record.time, record.id)
        else { return false }
        return localInfos[VaultPath.normalized(item.from)] != nil && localInfos[VaultPath.normalized(item.to)] == nil
    }

    /// A newer unlock of the note that has not finished (the readable file is not alone on the server, or the encrypted
    /// one is still there) and is young enough to be going on: a time that is far away counts from the moment this
    /// device first had the record, and after the wait window the unlock is taken for abandoned (the lock stands).
    private func isUnlockUnderWay(
        _ item: LockJournalRecord.Item, by unlock: UnlockMark?, after record: LockJournalRecord
    ) -> Bool {
        guard let unlock, !unlock.relocked, (unlock.time, unlock.id) > (record.time, record.id) else { return false }
        let counted = min(unlock.time.timeIntervalSince1970, unlock.seen)
        return clock() - counted < Self.lockWaitWindow
    }

    private static func cancelKey(_ record: String?, _ path: String) -> String { "\(record ?? "")\u{0}\(path)" }

    /// A journal file goes through the ordinary decision, but its failure is not the run's: the server may refuse
    /// `.note62/` (`note62d` does), and notes must sync all the same.
    func processJournalFile(_ path: String) async throws {
        defer { handled.insert(path) }
        do {
            try await process(path)
        } catch let error as SyncAdapterError {
            if error.abortsRun { throw error }
            noteJournalFailure(path, "\(error)")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            noteJournalFailure(path, "\(error)")
        }
    }

    /// A journal file that failed is reported, not a failure of the run (notes must sync all the same). A file that
    /// was listed and could not be downloaded goes to the persistent retry queue (`SyncState.lockRetry`): the change
    /// token moves on (the next incremental listing would not name an unchanged file again), and every run asks the
    /// server for the queued paths until they arrive or are gone, so one record that never downloads holds nothing.
    private func noteJournalFailure(_ path: String, _ message: String) {
        report.lockJournalFailures.append(.init(path: path, message: message))
        // An update of a file that is already here (`locked.json`, a key, a folder marker) is queued as well: the cursor
        // moves on, and the unchanged remote update would not be named again, so the local lock state would stay old.
        // A deletion that could not be applied (the metadata directory is not writable) is queued as well: the remote
        // deletion is not named again either, and the stale base entry would keep the old lock state for good. A
        // complete listing (a fallback after a restart of the server) names no deletions: a missing file is deleted.
        let deleted = remoteView.deleted.contains(path) || remoteView.isComplete
        guard remoteView.entries[path] != nil || (deleted && state.entries[path] != nil)
        else { return }
        unfetchedLockFiles.insert(path)
        if !state.lockRetry.contains(path) { state.lockRetry.append(path) }
    }

    /// The queued lock files (see ``SyncState/lockRetry``) that the listing of this run did not name: an incremental
    /// listing names a changed file once. They are asked for by path and join the listing, so the run tries them
    /// again. A path that the server no longer has (or that this run does not synchronize) leaves the queue; one
    /// that cannot be asked about stays. A queued path that already has a base entry (an update that could not be
    /// downloaded) is added only when the server version differs from the base.
    func addQueuedLockFiles() async throws {
        guard lock != nil else { return }
        for path in state.lockRetry where remoteView.entries[path] == nil {
            let gone = remoteView.deleted.contains(path) || remoteView.isComplete
            guard inScope(path), !skippedPaths.contains(path) else {
                state.lockRetry.removeAll { $0 == path }
                continue
            }
            // A deletion that is still to be applied here (the base entry is there) is decided again by this run;
            // it stays queued until that succeeds (a failure queues it anew).
            if gone {
                if state.entries[path] == nil { state.lockRetry.removeAll { $0 == path } }
                continue
            }
            do {
                guard let info = try await adapter.stat(path) else {
                    if state.entries[path] != nil {
                        remoteView.deleted.insert(path)  // the server no longer has it: the deletion is applied now
                    } else {
                        state.lockRetry.removeAll { $0 == path }
                    }
                    continue
                }
                guard info.size <= options.maximumFileSize else {
                    state.lockRetry.removeAll { $0 == path }
                    continue
                }
                if let base = state.entries[path], base.remoteVersion == info.version {
                    state.lockRetry.removeAll { $0 == path }  // nothing newer than what this device has
                    continue
                }
                var named = info
                named.path = path
                remoteView.entries[path] = named
                remoteRacy[path] = info.isRacy
            } catch let error as SyncAdapterError {
                if error.abortsRun { throw error }
                // Not known yet: it stays queued (the cursor is past its listing, nothing else would ask for it).
                unfetchedLockFiles.insert(path)
                report.lockJournalFailures.append(.init(path: path, message: "\(error)"))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                unfetchedLockFiles.insert(path)
                report.lockJournalFailures.append(.init(path: path, message: "\(error)"))
            }
        }
    }

    /// A record of the journal that was listed could not be downloaded, so the lock transitions it describes are not
    /// known. Every readable path that has an encrypted twin (`X.md` beside `X.md.n62lock`) may be the source of such a
    /// transition: the ordinary decision would take its removal on the server for a deletion (plain content into the
    /// history and the trash) or upload an edit of it readable beside the twin, and a retry of the journal could not
    /// undo either. They wait, like a lock that is under way, until the records can be fetched.
    private func holdTransitionCandidates() {
        let suffix = "." + LockedFile.pathExtension
        for path in order where !path.hasSuffix(suffix) && !LockStatePaths.isSynced(path) {
            let twin = path + suffix
            if remoteView.entries[twin] != nil || localInfos[twin] != nil { holdLocalFile(path) }
        }
    }

    /// How long a lock record whose encrypted file has not arrived keeps the readable file out of the ordinary
    /// decision (which would trash it). After that the record is taken for stale.
    static let lockWaitWindow: Double = 7 * 24 * 3600

    /// How long the encrypted backup of a file erased because of a record is kept.
    static let erasedCopyRetention: Double = 30 * 24 * 3600

    /// `item.from` (readable) became `item.to` (encrypted) on another device. Returns `false` when the item has to
    /// wait for a later run (the record is then not acknowledged). `recent` says whether the record is young enough
    /// to keep the readable file out of the ordinary decision (which would upload or trash it).
    private func applyLock(
        _ item: LockJournalRecord.Item, of record: LockJournalRecord, recent: Bool, support: SyncLockSupport
    ) async throws -> Bool {
        let from = VaultPath.normalized(item.from)
        let to = lockedTwin(of: item, in: record)
        // Only what the app writes (`X` to `X.n62lock`); anything else is not a lock of this file.
        guard item.to == item.from + "." + LockedFile.pathExtension, inScope(from) else { return true }
        guard !skippedPaths.contains(from) else { return wait(for: from, recent) }
        guard case .present(let hash) = try await localState(from, fresh: true).state else {
            // Not here yet (a first sync, or deleted here) while the other device is still in the middle of the
            // transition: the ordinary loop would download the readable file, and its later deletion would put
            // the plain content into the history and the trash. It waits for the removal on the server instead.
            if case .present = initialRemote(from) { return wait(for: from, recent) }
            // The readable file is not here, but this device may still keep it in the history and the trash.
            return try await sealKeptCopies(of: from, as: to, support: support)
        }
        // The other device is in the middle of the transition (the readable file is still on the server): wait. The
        // file is held, not just left unacknowledged: otherwise the ordinary comparison would upload an edit made
        // here readable and move the base, and the next run would take the edit for unchanged and erase it.
        guard case .absent = initialRemote(from) else { return wait(for: from, recent) }
        guard case .present = initialRemote(to) else {
            // The readable file is gone from the server and its encrypted twin has not arrived yet: the ordinary
            // decision would move the readable file to the trash and into the history. It waits instead.
            if recent { return wait(for: from, recent) }
            // The record is old and the twin is not at `to`: the locked note was moved, renamed or deleted on the
            // other device (#648). The readable file is not uploaded whatever happened to it here.
            return try await settleOrphanedLock(from, as: to, hash: hash, support: support)
        }
        // Without a base the file is not known to be the one that was locked (the state was reset, or it is a new
        // file with the same name): it is not uploaded readable next to its encrypted twin, and it is not erased.
        guard let base = state.entries[from] else { return wait(for: from, recent) }
        // The encrypted file must really be a lock container of a key this device has.
        guard let encryptedFile = try await fetchedLocalCopy(of: to) else {
            // The twin cannot be had now (the server refuses it, it is too large): the ordinary decision would
            // treat the readable file as deleted on the server (trash, plain snapshot) or upload a change of it.
            holdLocalFile(from)
            return false
        }
        guard LockedFile.looksLocked(encryptedFile), let kid = try? LockedFile.keyID(of: encryptedFile) else {
            return true  // not a container: a forged or damaged record, nothing is removed
        }
        guard support.hasKey(kid) else {
            holdLocalFile(from)
            return false
        }
        // The older versions of the note go the way of the file: encrypted in the history, gone from the trash. Before
        // the file is removed, so a failure leaves everything for the next run.
        guard await sealNow(from, as: to, support: support) else {
            holdLocalFile(from)
            return false
        }
        // The app must not save the readable file between the last look at it and its removal: the save would be
        // lost, the encrypted copy holding the older content.
        let name = localName(from)
        await local.holdWriters(name)
        do {
            let done =
                hash == base.hash
                ? try await eraseWithBackup(from, hash: hash, support: support)
                : try await keepEditedCopy(of: from, as: to, locked: encryptedFile, hash: hash, support: support)
            await local.releaseWriters(name)
            return done
        } catch {
            await local.releaseWriters(name)
            throw error
        }
    }

    /// The readable file waits (while the record is young) and the record stays unacknowledged.
    private func wait(for path: String, _ recent: Bool) -> Bool {
        if recent { holdLocalFile(path) }
        return false
    }

    /// The readable file is removed for good only after its content was stored, encrypted, in the local backup
    /// (`.note62/lock-erased/`): the container of the record is checked only formally (header and key id), so a
    /// forged record must not be able to destroy a file. When the backup cannot be written, the file stays.
    private func eraseWithBackup(_ from: String, hash: String, support: SyncLockSupport) async throws -> Bool {
        guard let data = try? await local.read(localName(from)), ContentHash.sha256Hex(data) == hash,
            let backup = support.encrypt(data)
        else {
            holdLocalFile(from)
            return false
        }
        do {
            try await local.keepErasedCopy(backup, of: from, at: Date(timeIntervalSince1970: clock()))
        } catch {
            holdLocalFile(from)
            return false
        }
        // Looked at again right before the removal: the file may have been edited in the meantime.
        guard case .present(let current) = try await localState(from, fresh: true).state, current == hash else {
            holdLocalFile(from)
            return false
        }
        try await local.erase(localName(from))
        finishLocalFile(from)
        report.lockErased.append(from)
        return true
    }

    /// `from` was edited here after it was locked on the other device: the edit is kept, encrypted, as a conflict
    /// copy next to the locked note. It is never uploaded readable.
    private func keepEditedCopy(
        of from: String, as to: String, locked: Data?, hash: String, support: SyncLockSupport
    ) async throws -> Bool {
        guard let data = try? await local.read(localName(from)) else {
            holdLocalFile(from)
            return false
        }
        guard let encrypted = support.encrypt(data) else {
            holdLocalFile(from)
            return false
        }
        for counter in 1...1000 {
            let copy = conflictCopyName(for: from, counter: counter) + "." + LockedFile.pathExtension
            guard remoteView.entries[copy] == nil, state.entries[copy] == nil else { continue }
            guard try await local.write(encrypted, to: copy, expectedHash: nil) else { continue }
            // The copy is written; only now does the readable file go (and only if it is still what was read).
            guard case .present(let current) = try await localState(from, fresh: true).state, current == hash else {
                holdLocalFile(from)
                return false
            }
            try await local.erase(localName(from))
            finishLocalFile(from)
            // The readable file is gone for good: what follows must not fail the run.
            localInfos[copy] = (try? await local.stat(copy)) ?? nil
            order.append(copy)
            // Without the twin (the locked note was moved or deleted) there is no other version to merge with.
            if let locked {
                do {
                    try await registerConflict(edit: (copy, encrypted), locked: (to, locked))
                } catch {
                    report.lockJournalFailures.append(.init(path: copy, message: "\(error)"))
                }
            }
            // Without the twin `to` does not exist: the report names the readable path the edit came from.
            report.conflicts.append(.init(path: locked == nil ? from : to, copyPath: copy))
            return true
        }
        holdLocalFile(from)
        return false
    }

    /// A lock of another device whose encrypted file is not at `to` any more and whose record is no longer young: the
    /// note was moved, renamed (also with its folder) or deleted there. A readable file here that is what was
    /// locked goes through the ordinary decision (the deletion, as before). One that was changed here is never
    /// uploaded (the rule "a change wins over a deletion" must not bring a locked note back readable): its content
    /// is kept encrypted as a copy of the note. A file without a base is not known to be the locked one and waits.
    private func settleOrphanedLock(
        _ from: String, as to: String, hash: String, support: SyncLockSupport
    ) async throws -> Bool {
        guard let base = state.entries[from] else {
            holdLocalFile(from)
            return false
        }
        // Unchanged: the ordinary decision (the deletion; the trash is local, nothing readable goes to the server).
        guard hash != base.hash else { return false }
        let name = localName(from)
        await local.holdWriters(name)
        do {
            let done = try await keepEditedCopy(of: from, as: to, locked: nil, hash: hash, support: support)
            await local.releaseWriters(name)
            return done
        } catch {
            await local.releaseWriters(name)
            throw error
        }
    }

    /// The encrypted copy of the edit and the locked note of the other device go to the conflict list, like any
    /// other conflict (the badge and the conflict window show it). Both versions are encrypted: nothing readable
    /// is stored. The copy is the local version (the edit), the locked note the remote one.
    func registerConflict(
        edit: (path: String, data: Data), locked: (path: String, data: Data), editIsRemote: Bool = false,
        sourceVersion: String? = nil
    ) async throws {
        let editHash = ContentHash.sha256Hex(edit.data)
        let lockedHash = ContentHash.sha256Hex(locked.data)
        try await storage.saveBaseContent(edit.data, hash: editHash)
        try await storage.saveBaseContent(locked.data, hash: lockedHash)
        // Each version keeps its origin: "mine" is the edit made here, or the locked note when the lock was made here.
        var conflict = SyncConflict(
            id: UUID().uuidString.lowercased(), path: edit.path, copyPath: locked.path, baseHash: nil,
            localHash: editIsRemote ? lockedHash : editHash, remoteHash: editIsRemote ? editHash : lockedHash,
            createdAt: clock(), device: options.deviceName)
        conflict.isLockConflict = true
        if editIsRemote {
            conflict.editIsRemote = true
            conflict.sourceVersion = sourceVersion
        }
        state.conflicts.append(conflict)
    }

    /// The readable file stays as it is this run: it is neither uploaded nor deleted.
    func holdLocalFile(_ path: String) {
        handled.insert(path)
        if !report.lockDeferred.contains(path) { report.lockDeferred.append(path) }
    }

    /// The encrypted file as downloaded on this device (it goes through the ordinary decision first), `nil` when
    /// it cannot be had now.
    func fetchedLocalCopy(of path: String) async throws -> Data? {
        // What the ignore rules of this vault (or the scope of the run) leave out is not downloaded: the readable
        // file waits instead (the caller holds it), never erased for a twin that cannot be had here.
        guard inScope(path), !skippedPaths.contains(path) else { return nil }
        do {
            try await process(path)
        } catch let error as SyncAdapterError {
            if error.abortsRun { throw error }
            return nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        handled.insert(path)
        guard (try? await local.stat(localName(path))) != nil else { return nil }
        return try? await local.read(localName(path))
    }

    func finishLocalFile(_ path: String) {
        state.entries[path] = nil
        localInfos[path] = nil
        localHashes[path] = nil
        localNames[path] = nil
        handled.insert(path)
    }

    /// Records that this device processed `ids` (its own file in `acks/`, so it never conflicts with another
    /// device); the journal is pruned by it.
    private func acknowledge(_ ids: Set<String>, known: Set<String>, support: SyncLockSupport) async throws {
        // Also with nothing processed: the first acknowledgement registers the device, so the journal is not pruned
        // before it has seen the records.
        let path = LockJournalAcks.path(device: support.deviceID)
        let current = try? await local.stat(path)
        let existing = current == nil ? nil : try? await local.read(path)
        guard
            let updated = try? LockJournalAcks.updated(existing, device: support.deviceID, adding: ids, records: known),
            updated != existing
        else { return }
        let expected = existing.map { ContentHash.sha256Hex($0) }
        do {
            guard try await local.write(updated, to: path, expectedHash: expected) else { return }
        } catch {
            report.lockJournalFailures.append(.init(path: path, message: "\(error)"))
            return
        }
        localInfos[path] = try await local.stat(path)
        localHashes[path] = nil
        try await processJournalFile(path)
    }
}
