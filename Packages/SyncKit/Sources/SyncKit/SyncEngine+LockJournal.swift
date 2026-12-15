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
    /// Whether this device has the key file of `kid` (the key that locked a file). A readable file is removed only
    /// when its encrypted twin is one this device can open: the key files are not synchronized yet, so a device
    /// without them would lose the content for good.
    public var hasKey: @Sendable (_ kid: String) -> Bool
    /// Stamps a new encrypted note (`data` at `path`, before it is written) as having the rewrite records `ids`
    /// (docs/16): its text was written against the vault after them. `ids` is `nil` when the journal could not be
    /// read whole. Throws when the stamps cannot be written, or when a local move ran since `token` was taken (its
    /// record may be missing from `ids` while the text has it); the note is not written then.
    public var stampNewNote: StampNewNote
    /// Taken before the rewrite records are read and handed to ``stampNewNote`` (`nil`: a move is running).
    public var rewriteToken: @Sendable () -> Int?

    public typealias StampNewNote =
        @Sendable (_ data: Data, _ path: String, _ ids: [String]?, _ token: Int?) throws
        -> Void

    public init(
        deviceID: String, encrypt: @escaping @Sendable (Data) -> Data?,
        hasKey: @escaping @Sendable (_ kid: String) -> Bool = { _ in false },
        stampNewNote: @escaping StampNewNote = { _, _, _, _ in }, rewriteToken: @escaping @Sendable () -> Int? = { 0 }
    ) {
        self.deviceID = deviceID
        self.encrypt = encrypt
        self.hasKey = hasKey
        self.stampNewNote = stampNewNote
        self.rewriteToken = rewriteToken
    }
}

extension SyncEngine {
    /// Transferred and applied before any other path is compared, so a lock on another device is not taken for a
    /// deletion of `X.md` and a new file `X.md.n62lock`: the readable file would go to the vault trash and the
    /// history, and a change made meanwhile would turn into a readable conflict copy.
    func processLockJournal() async throws {
        guard let lock else { return }
        let journal = order.filter { LockJournalPaths.isJournalFile($0) }
        let token = lock.rewriteToken()  // before the records are read: a move after it is noticed when stamping
        rewritesBeforeRun = (await localRewriteRecords(in: journal), token)
        for path in journal { try await processJournalFile(path) }
        if journalFetchFailed { holdTransitionCandidates() }
        // The backups of files erased earlier are kept for a limited time only.
        try? await local.removeErasedCopies(olderThan: Date(timeIntervalSince1970: clock() - Self.erasedCopyRetention))

        var records: [LockJournalRecord] = []
        var seenAt: [String: Double] = [:]  // when this device first had the record file
        var complete = true  // every record file that is here could be read
        for path in journal where !LockJournalPaths.isAck(path) {
            guard let data = try? await local.read(path), let record = LockJournalRecord.decode(data, at: path) else {
                if (try? await local.stat(path)) != nil { complete = false }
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
        try await acknowledge(processed, known: complete ? known : nil, support: lock)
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
            if try await applyLock(item, recent: recent, support: support) == false { complete = false }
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
                try await applyOwnLock(item, support: support)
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

    /// A journal file that failed is reported, not a failure of the run (notes must sync all the same). When it is
    /// a record that was listed and could not be downloaded, the change token does not move: the next incremental
    /// listing would not name an unchanged record again, and it would be lost.
    private func noteJournalFailure(_ path: String, _ message: String) {
        report.lockJournalFailures.append(.init(path: path, message: message))
        if localInfos[path] == nil && remoteView.entries[path] != nil { journalFetchFailed = true }
    }

    /// A record of the journal that was listed could not be downloaded, so the lock transitions it describes are not
    /// known. Every readable path that has an encrypted twin (`X.md` beside `X.md.n62lock`) may be the source of such a
    /// transition: the ordinary decision would take its removal on the server for a deletion (plain content into the
    /// history and the trash) or upload an edit of it readable beside the twin, and a retry of the journal could not
    /// undo either. They wait, like a lock that is under way, until the records can be fetched.
    private func holdTransitionCandidates() {
        let suffix = "." + LockedFile.pathExtension
        for path in order where !path.hasSuffix(suffix) && !LockJournalPaths.isJournalFile(path) {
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
        _ item: LockJournalRecord.Item, recent: Bool, support: SyncLockSupport
    ) async throws -> Bool {
        let from = VaultPath.normalized(item.from)
        let to = VaultPath.normalized(item.to)
        // Only what the app writes (`X` to `X.n62lock`); anything else is not a lock of this file.
        guard to == from + "." + LockedFile.pathExtension, inScope(from) else { return true }
        guard !skippedPaths.contains(from) else { return wait(for: from, recent) }
        guard case .present(let hash) = try await localState(from, fresh: true).state else {
            // Not here yet (a first sync, or deleted here) while the other device is still in the middle of the
            // transition: the ordinary loop would download the readable file, and its later deletion would put
            // the plain content into the history and the trash. It waits for the removal on the server instead.
            if case .present = initialRemote(from) { return wait(for: from, recent) }
            return true
        }
        // The other device is in the middle of the transition (the readable file is still on the server): wait. The
        // file is held, not just left unacknowledged: otherwise the ordinary comparison would upload an edit made
        // here readable and move the base, and the next run would take the edit for unchanged and erase it.
        guard case .absent = initialRemote(from) else { return wait(for: from, recent) }
        guard case .present = initialRemote(to) else {
            // The readable file is gone from the server and its encrypted twin has not arrived yet: the ordinary
            // decision would move the readable file to the trash and into the history. It waits instead.
            return wait(for: from, recent)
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
        if hash == base.hash { return try await eraseWithBackup(from, hash: hash, support: support) }
        return try await keepEditedCopy(of: from, locked: (to, encryptedFile), hash: hash, support: support)
    }

    /// The rewrite records this device had before the run brought new ones (`nil` when one cannot be read): the
    /// readable notes here have their rewrites, not those of the records that only arrive now.
    private func localRewriteRecords(in journal: [String]) async -> [String]? {
        var ids: [String] = []
        for path in journal where !LockJournalPaths.isAck(path) {
            guard (try? await local.stat(path)) != nil else { continue }
            guard let data = try? await local.read(path), let record = LockJournalRecord.decode(data, at: path) else {
                return nil
            }
            if record.kind == .rewrite { ids.append(record.id) }
        }
        return ids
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
        // Removed only with the content that was backed up: a save after the check above is kept.
        guard try await local.erase(localName(from), ifContentHash: hash) else {
            holdLocalFile(from)
            return false
        }
        finishLocalFile(from)
        report.lockErased.append(from)
        return true
    }

    /// `from` was edited here after it was locked on the other device: the edit is kept, encrypted, as a conflict
    /// copy next to the locked note. It is never uploaded readable.
    private func keepEditedCopy(
        of from: String, locked: (path: String, data: Data), hash: String, support: SyncLockSupport
    ) async throws -> Bool {
        let to = locked.path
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
            // A new locked note: stamped before it is written with the rewrites its text has (docs/16).
            do {
                try support.stampNewNote(encrypted, copy, rewritesBeforeRun.ids, rewritesBeforeRun.token)
            } catch {
                holdLocalFile(from)
                return false
            }
            guard try await local.write(encrypted, to: copy, expectedHash: nil) else { continue }
            // The copy is written; only now does the readable file go (and only if it is still what was read).
            guard case .present(let current) = try await localState(from, fresh: true).state, current == hash else {
                holdLocalFile(from)
                return false
            }
            // Removed only with the content that was copied: a save after the check above is kept (and kept
            // as another copy by a later run).
            guard try await local.erase(localName(from), ifContentHash: ContentHash.sha256Hex(data)) else {
                holdLocalFile(from)
                return false
            }
            finishLocalFile(from)
            // The readable file is gone for good: what follows must not fail the run.
            localInfos[copy] = (try? await local.stat(copy)) ?? nil
            order.append(copy)
            do {
                try await registerConflict(edit: (copy, encrypted), locked: locked)
            } catch {
                report.lockJournalFailures.append(.init(path: copy, message: "\(error)"))
            }
            report.conflicts.append(.init(path: to, copyPath: copy))
            return true
        }
        holdLocalFile(from)
        return false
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
    private func fetchedLocalCopy(of path: String) async throws -> Data? {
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
    /// `known` is `nil` when some record file could not be read: nothing the file names is dropped then.
    private func acknowledge(_ ids: Set<String>, known: Set<String>?, support: SyncLockSupport) async throws {
        // Also with nothing processed: the first acknowledgement registers the device, so the journal is not pruned
        // before it has seen the records.
        let path = LockJournalAcks.path(device: support.deviceID)
        let current = try? await local.stat(path)
        let existing = current == nil ? nil : try? await local.read(path)
        // `known` are the records of the scan at the start of the run: a record written since (a rename meanwhile),
        // whose progress the file may already hold, is looked up again before its entries would be dropped. The file
        // was read before the lookup, so every record it names already exists; a later change fails the write below.
        let mentioned = LockJournalAcks.mentioned(in: existing, device: support.deviceID)
        let records: Set<String>
        if let known {
            let dropped = mentioned.subtracting(known)
            records = dropped.isEmpty ? known : known.union(await presentRecords(among: dropped))
        } else {
            records = mentioned.union(ids)
        }
        guard
            let updated = try? LockJournalAcks.updated(
                existing, device: support.deviceID, adding: ids, records: records),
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

    /// The ids among `ids` whose record files are in the local journal now (all of them when it cannot be listed or a
    /// record file cannot be read: an entry is then kept rather than dropped).
    private func presentRecords(among ids: Set<String>) async -> Set<String> {
        guard let files = try? await local.scan() else { return ids }
        var present = Set<String>()
        for info in files
        where LockJournalPaths.isJournalFile(info.path) && !LockJournalPaths.isAck(info.path) {
            guard let data = try? await local.read(info.path),
                let record = LockJournalRecord.decode(data, at: info.path)
            else { return ids }
            if ids.contains(record.id) { present.insert(record.id) }
        }
        return present
    }
}
