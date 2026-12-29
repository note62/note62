import Foundation
import LockKit
import VaultKit

// How an attachment moves into the folder of a protected journal (docs/16): an encrypted copy in the journal, the links
// of the entries, the original encrypted in place, and only then the encrypted original goes. At every step the entries
// have their attachment, and nothing readable stays behind.

extension VaultSession {
    /// How the attachments that move look before anything is changed: a copy is the whole file only while they stay so.
    nonisolated static func moveStamps(_ job: LockJobInput) -> [String: LockFileStamp] {
        var stamps: [String: LockFileStamp] = [:]
        for path in job.plan.moving { stamps[path] = stampOf(path, vault: job.vault) }
        return stamps
    }

    /// Where the encrypted copy of a shared or moving attachment goes: a name beside it, or a path in a journal.
    nonisolated static func copyTarget(of path: String, in job: LockJobInput) -> String? {
        if let place = job.plan.placements[path] { return place }
        return job.copyNames[path]
    }

    /// The originals of `copies` (path to encrypted copy) that may go once they are encrypted.
    nonisolated static func leavingOriginals(
        _ copies: [String: String], in job: LockJobInput, tree: TreeItem?
    ) -> Set<String> {
        guard let tree else { return [] }
        return AttachmentProtection.removableOriginals(copies, vault: job.vault, tree: tree, session: job.session) ?? []
    }

    /// Encrypts `path` in place and removes the result when the copy in the journal replaces it.
    nonisolated static func encryptOriginal(
        _ path: String, copy: String?, in job: LockJobInput, into report: inout AttachmentProtectionReport
    ) -> AttachmentIssue.Reason? {
        let isUnchanged = job.moved[path].map { $0 == stampOf(path, vault: job.vault) } ?? false
        let result = AttachmentProtection.encryptInPlace(
            vault: job.vault, path: path, key: job.key, session: job.session)
        switch result {
        case .failure(let reason): return reason
        case .success(let stored):
            report.protected.append(stored)
            guard let copy, isUnchanged, AttachmentProtection.regularFile(job.vault, copy) != nil,
                let original = AttachmentProtection.regularFile(job.vault, stored), removeFile(original)
            else { return nil }
            report.protected[report.protected.count - 1] = copy
            report.moved[path] = copy
            return nil
        }
    }

    // MARK: - Recovery

    /// A move that an interrupted lock did not finish.
    struct PendingMove: Sendable {
        let from: String
        let copy: String
        /// Whether nothing needs the original any more; `nil` when it cannot be told now.
        let isFree: Bool?
        /// The copy was seen to hold what the original holds.
        let isProven: Bool
    }

    /// The move `item` belongs to, looked at before the original is encrypted; `nil` when it does not move.
    nonisolated static func pendingMove(
        of item: LockJournalRecord.Item, operation: [LockPendingMark], proven: [String: LockFileStamp], vault: Vault,
        session: LockSession?
    ) -> PendingMove? {
        guard operation.contains(where: { $0.moved?[item.from] != nil }),
            let copy = operation.lazy.compactMap({ mark in
                mark.record.items.first {
                    $0.mode == .copy && $0.from == item.from && !mark.existingTargets.contains($0.to)
                }?.to
            }).first
        else { return nil }
        let stored = [item.from, item.to].first { AttachmentProtection.regularFile(vault, $0) != nil }
        guard let stored else { return nil }  // it is gone already
        var isFree: Bool?
        if case .success(let tree) = scanInventory(vault) {
            isFree = AttachmentProtection.removableOriginals(
                [stored: copy], vault: vault, tree: tree, session: session
            )?.contains(stored)
        }
        let isProven = proven[item.from].map { $0 == stampOf(item.from, vault: vault) } ?? false
        return PendingMove(from: item.from, copy: copy, isFree: isFree, isProven: isProven)
    }

    /// Removes the original (encrypted by now) of a move. `false` when that waits until the notes are unlocked; an
    /// original that is still needed, or is not what the copy holds, stays encrypted where it is.
    nonisolated static func finishMove(_ move: PendingMove, vault: Vault, session: LockSession?) -> Bool {
        let stored = LockedAttachment.protectedName(for: move.from)
        guard let original = AttachmentProtection.regularFile(vault, stored) else { return true }
        guard let copy = AttachmentProtection.regularFile(vault, move.copy) else { return true }
        guard let isFree = move.isFree else { return false }
        guard isFree else { return true }
        if !move.isProven {
            guard let session else { return false }
            guard let kept = (try? Data(contentsOf: copy)).flatMap({ try? session.decrypt($0) }),
                let left = (try? Data(contentsOf: original)).flatMap({ try? session.decrypt($0) }), kept == left
            else { return true }
        }
        return removeFile(original)
    }
}
