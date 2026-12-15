import Foundation
import LockKit
import VaultKit

// The decisions of the recovery of one interrupted item (docs/16): what may be removed and what must stay.

extension VaultSession {
    nonisolated static func removeFile(_ url: URL) -> Bool {
        (try? FileManager.default.removeItem(at: url)) != nil
    }

    /// What is known about a target of an interrupted transition: whether the transition created it, and whether it
    /// still looks as the transition left it.
    struct Standing {
        let ours: Bool
        let unchanged: Bool
    }

    nonisolated static func stampOf(_ path: String, vault: Vault) -> LockFileStamp? {
        (try? vault.url(for: path)).flatMap { LockFileStamp.of($0) }
    }

    nonisolated static func recoverLock(
        _ item: LockJournalRecord.Item, standing: Standing, vault: Vault, key: LockPublicKey?,
        session: LockSession?, stamp: RewriteStamping? = nil
    ) -> RecoveredItem {
        guard let from = AttachmentProtection.regularFile(vault, item.from) else { return .settled }
        if let to = AttachmentProtection.regularFile(vault, item.to) {
            // Both files exist: the plain one goes only when the encrypted one is proven to hold the same bytes.
            if let session, let plain = try? Data(contentsOf: from), let locked = try? Data(contentsOf: to) {
                let proven = (try? session.decrypt(locked)) == plain
                if proven { return removeFile(from) ? .settled : .unresolved }
            }
            // Not proven. An encrypted file that was there before the transition is not ours (it may come from
            // another device): both files stay and the user is told.
            guard standing.ours else { return .kept(item.to) }
            // It is ours and the plain file is still here, so it is dropped and written again, but only when it
            // still looks as the transition left it: a file that was changed since (another device, a synchronization)
            // is not removed on a guess.
            // A file that cannot be read says nothing about itself: the decision waits, it is not dropped. One that does
            // not parse is dropped too, but only when its stamp is the recorded one: otherwise it may be a newer
            // version (an editor, a synchronization), and it stays and is reported.
            guard RecoveryIO.read(to) != nil else { return .unresolved }
            guard standing.unchanged else { return key == nil ? .unresolved : .kept(item.to) }
            guard key != nil, removeFile(to) else { return .unresolved }
        }
        guard let key else { return .unresolved }
        if item.isAttachment {
            // As in the regular lock: an attachment that cannot be encrypted (too big now, unreadable, changed) stays
            // readable and is reported, it does not wait for ever behind a note that is locked meanwhile.
            switch AttachmentProtection.encryptInPlace(vault: vault, path: item.from, key: key, session: session) {
            case .success: return .settled
            case .failure: return .readable(item.from)
            }
        }
        if case .success = encryptInPlace(vault: vault, path: item.from, key: key, stamp: stamp) { return .settled }
        return .unresolved
    }

    nonisolated static func recoverUnlock(
        _ item: LockJournalRecord.Item, standing: Standing, vault: Vault, session: LockSession?
    ) -> RecoveredItem {
        guard let from = AttachmentProtection.regularFile(vault, item.from) else { return .settled }
        if let to = AttachmentProtection.regularFile(vault, item.to) {
            if let session, let locked = try? Data(contentsOf: from), let plain = try? Data(contentsOf: to) {
                let proven = (try? session.decrypt(locked)) == plain
                if proven { return removeFile(from) ? .settled : .unresolved }
            }
            // A plain file that was there before is not ours (a newer text the unlock refused to replace): it
            // stays. Only the file this transition wrote and did not finish is taken back.
            guard standing.ours else { return .kept(item.to) }
            // Taken back only when it still looks as the transition left it (an editor may have changed it since).
            // A changed file stays, and so does the encrypted source: nothing is lost. Without the key and without
            // a stamp nothing can be shown either way, so the decision waits.
            guard standing.unchanged else { return session == nil ? .unresolved : .kept(item.to) }
            guard removeFile(to) else { return .unresolved }
        }
        guard let session else { return .settled }  // the note stays protected; nothing more to do without the key
        if item.isAttachment {
            let done = try? AttachmentProtection.decryptInPlace(vault: vault, path: item.from, session: session).get()
            return done != nil ? .settled : .unresolved
        }
        if case .success = decryptInPlace(vault: vault, path: item.from, session: session) { return .settled }
        return .unresolved
    }
}
