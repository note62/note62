import Foundation
import LockKit
import VaultKit

extension SyncEngine {
    /// The encrypted file of an in-place lock. An attachment that moved into the folder of a journal is not at `to` any
    /// more: the same record names its encrypted copy there (docs/16).
    func lockedTwin(of item: LockJournalRecord.Item, in record: LockJournalRecord) -> String {
        func exists(_ path: String) -> Bool {
            if case .present = initialRemote(path) { return true }
            return localInfos[path] != nil
        }
        let to = VaultPath.normalized(item.to)
        guard item.isAttachment, !exists(to) else { return to }
        let copy = record.items.first { $0.mode == .copy && $0.from == item.from }
        return copy.map { VaultPath.normalized($0.to) }.flatMap { exists($0) ? $0 : nil } ?? to
    }

    /// A lock made on this device: the versions the history still holds of the readable note are sealed (the app does
    /// not reach the history of the synchronization when it locks). Only for a note whose encrypted file is here and the
    /// readable one is not.
    func sealOwnLock(
        _ item: LockJournalRecord.Item, of record: LockJournalRecord, support: SyncLockSupport
    ) async {
        let from = VaultPath.normalized(item.from)
        let to = lockedTwin(of: item, in: record)
        guard item.to == item.from + "." + LockedFile.pathExtension, localInfos[from] == nil, localInfos[to] != nil,
            await hasKeptCopies(of: from),
            let twin = try? await local.read(localName(to)), LockedFile.looksLocked(twin),
            let kid = try? LockedFile.keyID(of: twin), support.hasKey(kid)
        else { return }
        _ = await sealNow(from, as: to, support: support)
    }

    /// The readable note is not here (it was removed, or never downloaded) and its encrypted twin is on the server: what
    /// this device keeps of the readable note in the history and the trash is sealed or removed all the same.
    /// `false` when that has to wait (no key yet and the history holds versions, or a failure).
    func sealKeptCopies(of from: String, as to: String, support: SyncLockSupport) async throws -> Bool {
        guard case .present = initialRemote(to), inScope(to), !skippedPaths.contains(to) else { return true }
        let pending = await hasKeptCopies(of: from)
        guard let twin = try await fetchedLocalCopy(of: to) else { return !pending }
        guard LockedFile.looksLocked(twin), let kid = try? LockedFile.keyID(of: twin) else { return true }
        guard support.hasKey(kid) else { return !pending }
        return await sealNow(from, as: to, support: support)
    }

    /// Whether the history or the trash of this device still holds a readable copy of `path`.
    private func hasKeptCopies(of path: String) async -> Bool {
        if await history.hasVersions(of: path) { return true }
        if await history.hasLeftovers() { return true }
        return await local.hasTrashed(path)
    }

    /// The readable versions of `from` in the history become the encrypted versions of `to`, and its readable copies in
    /// the vault trash are removed (only the public key is needed). `false` on a failure (reported).
    func sealNow(_ from: String, as to: String, support: SyncLockSupport) async -> Bool {
        do {
            try await history.sealVersions(of: from, as: to, using: support.encrypt)
            _ = try await local.forgetTrashed(from)
            return true
        } catch {
            report.lockJournalFailures.append(.init(path: from, message: "\(error)"))
            return false
        }
    }
}
