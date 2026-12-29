import Foundation
import LockKit
import VaultKit

extension SyncEngine {
    /// `item.from` was locked (here, or by another device and already applied here: `from` is gone, `to` is the
    /// encrypted file) while another device
    /// uploaded a different version of `from`. The ordinary decision would download it and leave a readable file
    /// next to the encrypted one. The other version is kept encrypted as a conflict copy and the readable file on
    /// the server is deleted (only if it is still that version). A server version that equals the base is left to
    /// the ordinary decision (a plain deletion).
    func applyOwnLock(
        _ item: LockJournalRecord.Item, of record: LockJournalRecord, support: SyncLockSupport
    ) async throws {
        let from = VaultPath.normalized(item.from)
        let to = lockedTwin(of: item, in: record)
        guard item.to == item.from + "." + LockedFile.pathExtension, inScope(from), !skippedPaths.contains(from),
            !handled.contains(from)
        else { return }
        // The cheap check first (this runs for every item of every lock record): the readable file is on the server.
        guard case .present = initialRemote(from) else { return }
        guard case .absent = try await localState(from, fresh: true).state,
            case .present = try await localState(to, fresh: true).state
        else { return }
        // Without a base (the lock was synchronized and the base went with it) a readable file on the server is a
        // late upload of another device; the encrypted twin on the server tells the lock is still in force (an
        // unlock elsewhere removes it).
        let base = state.entries[from]
        guard base != nil || isPresentRemotely(to) else { return }
        guard let remote = try? await adapter.read(from) else {
            holdLocalFile(from)
            return
        }
        if let base, ContentHash.sha256Hex(remote.data) == base.hash { return }
        // A version that can collide with a later write of the same size proves nothing: the file is deleted only
        // after the same content has stayed for the racy window (as the ordinary synchronization waits for it).
        guard await racyVersionSettled(from, remote: remote) else {
            holdLocalFile(from)
            return
        }
        guard let locked = try? await local.read(localName(to)), let encrypted = support.encrypt(remote.data) else {
            holdLocalFile(from)
            return
        }
        // Retried (the deletion was refused before): the version that was preserved is reused, not copied again. A
        // version that can collide with another write (`isRacy`: coarse timestamps, weak ETags) proves nothing about
        // the content, so then the edit is preserved again, never dropped for a copy of another one.
        var preserved =
            remote.info.isRacy
            ? nil
            : state.conflicts.first {
                $0.isLockConflict == true && $0.editIsRemote == true && $0.isOpen && $0.copyPath == to
                    && $0.sourceVersion == remote.info.version
            }?.path
        if let existing = preserved, (try? await local.stat(existing)) == nil { preserved = nil }
        if preserved == nil {
            preserved = try await preserveEdit(
                encrypted, of: from, locked: (to, locked), sourceVersion: remote.info.version)
        }
        guard preserved != nil else {
            holdLocalFile(from)
            return
        }
        // Without conditional requests the server cannot refuse the deletion of a changed file: the version is looked
        // at right before it (as `deleteRemote` does), and a changed source is held for the next run.
        guard await sourceStillMatches(from, remote: remote) else {
            holdLocalFile(from)
            return
        }
        do {
            try await adapter.delete(from, ifVersion: remote.info.version)
        } catch {
            // Changed again meanwhile (or refused): the readable file stays on the server and is not downloaded.
            report.lockRefused.append(.init(path: from, message: "\(error)"))
            holdLocalFile(from)
            return
        }
        finishLocalFile(from)
        report.deletedRemote.append(from)
        return
    }

    /// Writes the other device's edit as an encrypted conflict copy of `from` and registers the conflict. `nil` when
    /// no free name was found.
    private func preserveEdit(
        _ encrypted: Data, of from: String, locked: (path: String, data: Data), sourceVersion: String
    ) async throws -> String? {
        for counter in 1...1000 {
            let copy = conflictCopyName(for: from, counter: counter) + "." + LockedFile.pathExtension
            guard remoteView.entries[copy] == nil, state.entries[copy] == nil else { continue }
            guard try await local.write(encrypted, to: copy, expectedHash: nil) else { continue }
            localInfos[copy] = (try? await local.stat(copy)) ?? nil
            order.append(copy)
            do {
                try await registerConflict(
                    edit: (copy, encrypted), locked: locked, editIsRemote: true, sourceVersion: sourceVersion)
            } catch {
                report.lockJournalFailures.append(.init(path: copy, message: "\(error)"))
            }
            report.conflicts.append(.init(path: locked.path, copyPath: copy))
            return copy
        }
        return nil
    }

    private func isPresentRemotely(_ path: String) -> Bool {
        if case .present = initialRemote(path) { return true }
        return false
    }

    /// A racy version (coarse timestamps, weak ETags): the first sight only notes the content, a later run deletes
    /// when the same content was there for the whole window. Another content starts the waiting again.
    private func racyVersionSettled(_ path: String, remote: RemoteFile) async -> Bool {
        guard remote.info.isRacy else { return true }
        let hash = ContentHash.sha256Hex(remote.data)
        guard let seen = racyLockSeen[path], seen.hash == hash else {
            racyLockSeen[path] = (hash, clock())
            return false
        }
        return clock() - seen.at >= options.racyWindow
    }

    /// A server that can refuse a conditional deletion does the check itself; any other is asked right before. A
    /// racy version cannot be trusted either way: the content is read again and has to be the one that was kept.
    private func sourceStillMatches(_ path: String, remote: RemoteFile) async -> Bool {
        if remote.info.isRacy {
            guard let again = try? await adapter.read(path) else { return false }
            return again.data == remote.data
        }
        guard !adapter.capabilities.contains(.conditionalWrite) else { return true }
        return (try? await remoteMatches(path, expected: .present(version: remote.info.version, hash: nil))) == true
    }
}
