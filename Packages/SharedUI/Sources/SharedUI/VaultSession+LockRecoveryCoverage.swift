import Foundation
import LockKit
import VaultKit

// The checks of the regular lock (docs/16), run again by the recovery of an interrupted lock over a fresh tree: the
// vault may have changed between the crash and the restart (an editor added an attachment and a link, another note
// started to use an attachment). The recovery has no shorter way than `runLock`.

extension VaultSession {
    enum Coverage {
        case covered
        /// The note links to a readable attachment the transition does not protect, or an attachment is used by
        /// another note now: nothing is encrypted.
        case uncovered
        /// The vault cannot be looked at: the decision waits.
        case unknown
    }

    /// The check that belongs to the direction of the transition (an unlock without the key releases nothing).
    nonisolated static func recoveryCoverage(
        of item: LockJournalRecord.Item, mark: LockPendingMark, operation: [LockPendingMark], vault: Vault,
        session: LockSession?
    ) -> Coverage {
        if mark.record.direction == .lock {
            return lockCoverage(of: item, mark: mark, operation: operation, vault: vault)
        }
        guard let session else { return .covered }
        return releaseCoverage(of: item, operation: operation, vault: vault, session: session)
    }

    /// Whether the lock item may be carried out now. A note must link to nothing readable that its plan did not
    /// cover (without a recorded plan: nothing but the attachments of its operation); an attachment must not be
    /// used by a readable note outside the operation.
    nonisolated static func lockCoverage(
        of item: LockJournalRecord.Item, mark: LockPendingMark, operation: [LockPendingMark], vault: Vault
    ) -> Coverage {
        guard item.mode == .inPlace, AttachmentProtection.regularFile(vault, item.from) != nil else { return .covered }
        guard case .success(let tree) = scanInventory(vault) else { return .unknown }
        let items = operation.flatMap { $0.record.items }
        if item.isAttachment {
            let notes = items.filter { !$0.isAttachment && $0.mode == .inPlace }.map(\.from)
            let shared = AttachmentProtection.sharedNow(paths: [item.from], vault: vault, tree: tree, locking: notes)
            return shared.isEmpty ? .covered : .uncovered
        }
        var plan = AttachmentProtectionPlan()
        plan.links[item.from] = mark.covered?[item.from] ?? items.filter(\.isAttachment).map(\.from)
        // The files the plan knew as included (a mark without them, written before they were kept: any covered one).
        plan.included = Set(mark.included ?? plan.links[item.from] ?? [])
        return AttachmentProtection.note(item.from, isCoveredBy: plan, vault: vault, tree: tree)
            ? .covered : .uncovered
    }

    /// Whether the attachment of an unlock may become readable: no protected note links to it now (the notes the
    /// operation already decrypted aside).
    nonisolated static func releaseCoverage(
        of item: LockJournalRecord.Item, operation: [LockPendingMark], vault: Vault, session: LockSession
    ) -> Coverage {
        guard item.isAttachment, AttachmentProtection.regularFile(vault, item.from) != nil else { return .covered }
        guard case .success(let tree) = scanInventory(vault) else { return .unknown }
        // A note of the operation that is still protected counts like any other: it may link to the attachment.
        let notes = operation.flatMap { $0.record.items }
            .filter { !$0.isAttachment && AttachmentProtection.regularFile(vault, $0.from) == nil }.map(\.from)
        guard
            let linked = AttachmentProtection.stillReferenced(
                vault: vault, tree: tree, releasing: notes, session: session)
        else { return .unknown }
        return linked.contains(item.from) ? .uncovered : .covered
    }
}
