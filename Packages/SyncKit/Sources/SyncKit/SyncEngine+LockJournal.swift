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

    public init(deviceID: String, encrypt: @escaping @Sendable (Data) -> Data?) {
        self.deviceID = deviceID
        self.encrypt = encrypt
    }
}

extension SyncEngine {
    /// Transferred and applied before any other path is compared, so a lock on another device is not taken for a
    /// deletion of `X.md` and a new file `X.md.n62lock`: the readable file would go to the vault trash and the
    /// history, and a change made meanwhile would turn into a readable conflict copy.
    func processLockJournal() async throws {
        guard let lock else { return }
        let journal = order.filter { LockJournalPaths.isJournalFile($0) }
        for path in journal { try await processJournalFile(path) }

        var records: [LockJournalRecord] = []
        var known = Set<String>()
        for path in journal where !LockJournalPaths.isAck(path) {
            guard let data = try? await local.read(path), let record = LockJournalRecord.decode(data, at: path) else {
                continue
            }
            known.insert(record.id)
            records.append(record)
        }
        records.sort { ($0.time, $0.id) < ($1.time, $1.id) }

        var processed = Set<String>()
        for record in records where record.device != lock.deviceID && record.kind == .transition {
            var complete = true
            if record.direction == .lock {
                for item in record.items where item.mode == .inPlace {
                    if try await applyLock(item, support: lock) == false { complete = false }
                }
            }
            // An unlock needs nothing here: the encrypted file that goes away holds no readable content.
            if complete { processed.insert(record.id) }
        }
        try await acknowledge(processed, known: known, support: lock)
    }

    /// A journal file goes through the ordinary decision, but its failure is not the run's: the server may refuse
    /// `.note62/` (`note62d` does), and notes must sync all the same.
    func processJournalFile(_ path: String) async throws {
        defer { handled.insert(path) }
        do {
            try await process(path)
        } catch let error as SyncAdapterError {
            if error.abortsRun { throw error }
            report.lockJournalFailures.append(.init(path: path, message: "\(error)"))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            report.lockJournalFailures.append(.init(path: path, message: "\(error)"))
        }
    }

    /// `item.from` (readable) became `item.to` (encrypted) on another device. Returns `false` when the item has to
    /// wait for a later run.
    private func applyLock(_ item: LockJournalRecord.Item, support: SyncLockSupport) async throws -> Bool {
        let from = VaultPath.normalized(item.from)
        let to = VaultPath.normalized(item.to)
        // Only when the encrypted file is on the server: a stale record (the lock was undone, or it never got
        // there) must not remove anything.
        guard case .present = initialRemote(to), inScope(from), !skippedPaths.contains(from) else { return true }
        guard case .present(let hash) = try await localState(from, fresh: true).state else { return true }
        guard let base = state.entries[from] else { return true }  // never synchronized: it is the user's new file
        if hash == base.hash {
            try await local.erase(localName(from))
            finishLocalFile(from)
            report.lockErased.append(from)
            return true
        }
        // Edited here after it was locked there: the edit is kept, encrypted, as a conflict copy next to the
        // locked note. It is never uploaded readable.
        guard let data = try? await local.read(localName(from)) else { return false }
        guard let encrypted = support.encrypt(data) else {
            handled.insert(from)
            report.lockDeferred.append(from)
            return false
        }
        for counter in 1...1000 {
            let copy = conflictCopyName(for: from, counter: counter) + "." + LockedFile.pathExtension
            guard remoteView.entries[copy] == nil, state.entries[copy] == nil else { continue }
            guard try await local.write(encrypted, to: copy, expectedHash: nil) else { continue }
            // The copy is written; only now does the readable file go (and only if it is still what was read).
            guard case .present(let current) = try await localState(from, fresh: true).state, current == hash else {
                handled.insert(from)
                report.lockDeferred.append(from)
                return false
            }
            try await local.erase(localName(from))
            finishLocalFile(from)
            localInfos[copy] = try await local.stat(copy)
            order.append(copy)
            report.conflicts.append(.init(path: to, copyPath: copy))
            return true
        }
        handled.insert(from)
        report.lockDeferred.append(from)
        return false
    }

    private func finishLocalFile(_ path: String) {
        state.entries[path] = nil
        localInfos[path] = nil
        localHashes[path] = nil
        localNames[path] = nil
        handled.insert(path)
    }

    /// Records that this device processed `ids` (its own file in `acks/`, so it never conflicts with another
    /// device); the journal is pruned by it.
    private func acknowledge(_ ids: Set<String>, known: Set<String>, support: SyncLockSupport) async throws {
        guard !ids.isEmpty else { return }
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
