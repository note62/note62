import Foundation
import LockKit
import VaultKit

// The recovery of the transitions an earlier run did not end (docs/16): one pass over the pending marks.

extension VaultSession {
    /// The reads and writes of the recovery that a test replaces to make them fail (it must not depend on file
    /// permissions, which differ for the user that runs the tests).
    enum RecoveryIO {
        @TaskLocal static var read: @Sendable (URL) -> Data? = { try? Data(contentsOf: $0) }
        @TaskLocal static var append: @Sendable (LockJournalStorage, LockJournalRecord) -> Bool = {
            (try? $0.append($1)) != nil
        }
    }

    struct RecoveryResult: Sendable {
        var changed = false
        /// Files the interrupted transition did not create and that stand in its way: they are kept.
        var kept: [String] = []
        /// Items the checks of the regular lock refused (a link or a user of an attachment that is new): left as they
        /// are, and the failure is reported.
        var uncovered: [String] = []
        /// Attachments the recovery could not encrypt or copy (too big now, unreadable, a copy that cannot be proven):
        /// they stay readable, as in the regular lock, and the failure is reported.
        var readable: [String] = []
    }

    enum RecoveredItem {
        case settled
        case unresolved
        case kept(String)
        /// The attachment could not be encrypted and stays readable: reported, and the lock of it is withdrawn.
        case readable(String)
    }

    /// What making the copies of an interrupted lock came to.
    struct CopyOutcome: Sendable {
        /// The originals that stay readable: the copy could not be made or proven, or a note could not be redirected.
        var readable = Set<String>()
        var changed = false
        /// The vault cannot be looked at: nothing of the operation is decided yet.
        var deferred = false
    }

    /// `device` stamps the notes the recovery locks as including the rewrite records that exist (docs/16); `nil` only in
    /// tests that have no rewrite records.
    nonisolated static func recoverPending(
        vault: Vault, journal: LockJournalStorage, key: LockPublicKey?, session: LockSession?, device: String? = nil
    ) -> RecoveryResult {
        let marks = journal.pending()
        // What the recovery writes again is remembered for the marks as well (a crash during the recovery).
        let witness = publishWitness(journal, marks.map(\.record))
        return PublishWitness.$record.withValue(witness) {
            var run = RecoveryRun(vault: vault, journal: journal, key: key, session: session, device: device)
            for mark in marks { run.recover(mark, of: marks) }
            run.finishCompleted()
            return run.result
        }
    }

    /// One run over the pending marks: what is decided for one mark (the copies of its operation, the attachments that
    /// still wait) is known to the next.
    private struct RecoveryRun {
        let vault: Vault
        let journal: LockJournalStorage
        let key: LockPublicKey?
        let session: LockSession?
        let device: String?
        var result = RecoveryResult()
        /// The copies of each operation, made once.
        var copies: [String: CopyOutcome] = [:]
        /// Attachments whose encryption is still to be done: the notes that link to them wait as well.
        var waiting = Set<String>()
        /// The operations (by id) that have a part still to be decided, and the parts that are done so far. A part is
        /// marked done only when every part of its operation is: a note that could not be read now may be decrypted
        /// later, and the attachments in another part still wait for it.
        var openOperations = Set<String>()
        var completed: [(id: String, operation: String)] = []

        init(vault: Vault, journal: LockJournalStorage, key: LockPublicKey?, session: LockSession?, device: String?) {
            self.vault = vault
            self.journal = journal
            self.key = key
            self.session = session
            self.device = device
        }

        mutating func recover(_ mark: LockPendingMark, of marks: [LockPendingMark]) {
            let record = mark.record
            // The parts of one operation (a large one is split into several records) are recovered together: a copy
            // and the notes that link to it may be in different parts.
            let group = marks.filter { mark.operation != nil && $0.operation == mark.operation }
            let operation = group.isEmpty ? [mark] : group
            // The record may not have reached the journal (the crash came between the two writes). When it is not
            // there and cannot be written, nothing is carried out: the mark waits, as the regular lock does not begin.
            let operationID = mark.operation ?? record.id
            if (try? journal.append(record)) == nil, !journal.records().contains(where: { $0.id == record.id }) {
                openOperations.insert(operationID)
                return
            }
            guard resumeCopies(of: mark, operation: operation) else {
                openOperations.insert(operationID)
                return
            }
            var unresolved = false
            var refused = Set<String>()  // the sources the checks of the regular lock refused
            // An item withdrawn by an earlier run stays as it is: the other devices ignore its transition, so locking
            // it now would leave them its readable copy.
            let withdrawn = withdrawnSources(of: record)
            for item in record.items where item.mode == .inPlace && !withdrawn.contains(item.from) {
                recover(item, of: mark, operation: operation, unresolved: &unresolved, refused: &refused)
            }
            // What was refused is withdrawn, so that the other devices do not remove their readable copy.
            // A withdrawal that cannot be written keeps the mark, so that it is written again.
            if !VaultSession.cancelUnfinished(journal, [record], failed: refused, device: record.device).isEmpty {
                unresolved = true
            }
            if unresolved {
                openOperations.insert(operationID)
            } else {
                completed.append((record.id, operationID))
            }
        }

        /// The sources of `record` that a cancellation in the journal withdrew.
        private func withdrawnSources(of record: LockJournalRecord) -> Set<String> {
            guard record.direction == .lock else { return [] }
            let cancels = journal.records().filter { $0.kind == .cancel && $0.cancels == record.id }
            return Set(cancels.flatMap { $0.items.map(\.from) })
        }

        /// Marks the parts of the operations that are decided as a whole.
        func finishCompleted() {
            for part in completed where !openOperations.contains(part.operation) { journal.finishPending(id: part.id) }
        }

        /// The copies and the redirected links come before any note of the operation is locked, as in `runLock`.
        /// `false` when the mark has to wait (no key, or the vault cannot be looked at).
        private mutating func resumeCopies(of mark: LockPendingMark, operation: [LockPendingMark]) -> Bool {
            guard mark.record.direction == .lock,
                operation.contains(where: { $0.record.items.contains { $0.mode == .copy } })
            else { return true }
            guard let key else { return false }  // stays pending until the key can be read
            let operationID = mark.operation ?? mark.record.id
            guard copies[operationID] == nil else { return true }
            let made = VaultSession.resumeCopies(operation, vault: vault, key: key, session: session)
            guard !made.deferred else { return false }
            copies[operationID] = made
            if made.changed { result.changed = true }
            result.readable.append(contentsOf: made.readable.sorted())
            return true
        }

        private mutating func recover(
            _ item: LockJournalRecord.Item, of mark: LockPendingMark, operation: [LockPendingMark],
            unresolved: inout Bool, refused: inout Set<String>
        ) {
            let record = mark.record
            let locking = record.direction == .lock
            let before = (exists(item.from), exists(item.to))
            // Without the key the protected notes cannot be read: an attachment is released only once the notes of
            // its operation are plain. With it, the check below asks each protected note whether it links to it.
            if !locking, item.isAttachment, session == nil, VaultSession.hasProtectedNote(operation, vault: vault) {
                return
            }
            // Notes of the operation that are plain already were decrypted by the interrupted run: its attachments wait
            // for the key and keep the marks, or a later unlock would leave them encrypted for good.
            let waitsForKey =
                !locking && item.isAttachment && session == nil && exists(item.from)
                && VaultSession.hasDecryptedNote(operation, vault: vault)
            if waitsForKey {
                unresolved = true
                return
            }
            // A note is not locked while an attachment it links to still waits to be encrypted: that would leave
            // the note locked with a readable attachment and no word about it.
            if locking, !item.isAttachment, linksToWaiting(item.from, mark: mark, operation: operation) {
                unresolved = true
                return
            }
            // The same checks as the regular transition, over the tree as it is now.
            let coverage = VaultSession.recoveryCoverage(
                of: item, mark: mark, operation: operation, vault: vault, session: session)
            switch coverage {
            case .covered: break
            case .unknown:
                unresolved = true
                if locking, item.isAttachment { waiting.insert(item.from) }
                return
            case .uncovered:
                refused.insert(item.from)
                result.uncovered.append(item.from)
                return
            }
            let standing = VaultSession.Standing(
                ours: !Set(mark.existingTargets).contains(item.to),
                // The target still looks as the transition left it: only then it may be taken back.
                unchanged: mark.published?[item.to].map { $0 == VaultSession.stampOf(item.to, vault: vault) } ?? false)
            // A plain note has the text every existing rewrite record produces (the links of plain notes are rewritten at
            // once): locked here, it is stamped so, as in the regular lock, or the next replay would move its links
            // again. When the stamps cannot be written, the note is not locked now and the transition waits.
            var included: [String] = []
            if locking, !item.isAttachment, exists(item.from) {
                guard let ids = rewritesToInclude() else {
                    unresolved = true
                    return
                }
                included = ids
            }
            let outcome =
                locking
                ? VaultSession.recoverLock(
                    item, standing: standing, vault: vault, key: key, session: session, stamp: stamping(included))
                : VaultSession.recoverUnlock(item, standing: standing, vault: vault, session: session)
            if take(outcome, of: item, locking: locking, included: included, refused: &refused) { unresolved = true }
            if before != (exists(item.from), exists(item.to)) { result.changed = true }
        }

        private func exists(_ path: String) -> Bool { AttachmentProtection.regularFile(vault, path) != nil }

        /// Records what the recovery of one item came to; true when the item is still to be decided.
        private mutating func take(
            _ outcome: RecoveredItem, of item: LockJournalRecord.Item, locking: Bool, included: [String],
            refused: inout Set<String>
        ) -> Bool {
            switch outcome {
            case .settled:
                // The note that was locked now gets its stamps; without them the transition waits.
                return !included.isEmpty && !exists(item.from) && !stampIncluded(included, in: item.to)
            case .unresolved:
                if locking, item.isAttachment { waiting.insert(item.from) }
                return true
            case .readable(let path):
                result.readable.append(path)
                refused.insert(item.from)
            case .kept(let path):
                result.kept.append(path)
                // A lock that stops here (the encrypted file is not ours, or not proven) is abandoned: the other
                // devices must not go on treating the readable source as locked.
                if locking { refused.insert(item.from) }
            }
            return false
        }

        /// The rewrite records a note locked now includes, once it is sure their stamps can be written; `nil` when a
        /// record cannot be read or the progress cannot be written.
        private func rewritesToInclude() -> [String]? {
            guard let records = journal.recordsIfComplete() else { return nil }
            let ids = records.filter { $0.kind == .rewrite }.map(\.id)
            guard !ids.isEmpty else { return [] }
            guard let device, (try? journal.recordRewriteProgress([:], device: device)) != nil else { return nil }
            return ids
        }

        /// Stamps a note the recovery encrypts as having the records `ids`, before its file is written (docs/16).
        private func stamping(_ ids: [String]) -> VaultSession.RewriteStamping? {
            guard !ids.isEmpty, let device else { return nil }
            let inclusion = RewriteInclusion(journal: journal, device: device, ids: ids)
            return { try inclusion.stamp($0, at: $1) }
        }

        /// Stamps the locked note at `path` as having the records `ids` (one that was encrypted before, by the
        /// interrupted lock).
        private func stampIncluded(_ ids: [String], in path: String) -> Bool {
            guard let device, let url = try? vault.url(for: path), let data = RecoveryIO.read(url) else { return false }
            let hash = LockRewriteStamp.hash(of: data)
            var entries: [String: [String: LockRewriteStamp]] = [:]
            for id in ids { entries[id] = [path: LockRewriteStamp(before: hash, after: hash)] }
            return (try? journal.recordRewriteProgress(entries, device: device)) != nil
        }

        private func linksToWaiting(_ note: String, mark: LockPendingMark, operation: [LockPendingMark]) -> Bool {
            let linked =
                mark.covered?[note] ?? operation.flatMap(\.record.items).filter(\.isAttachment).map(\.from)
            return linked.contains(where: waiting.contains)
        }
    }

    /// A lock that was interrupted before the encrypted copies of the shared attachments were made, or before the
    /// links of the notes were redirected to them: the copies are made now and the notes that are still plain are
    /// redirected, so the notes are not locked with links to the readable originals. Idempotent (a link that was
    /// redirected already points to nothing that is renamed). A copy that was there before the transition is not
    /// ours and is left alone, and so is an original that cannot be copied: it stays readable, as when the user
    /// keeps it so.
    nonisolated static func resumeCopies(
        _ operation: [LockPendingMark], vault: Vault, key: LockPublicKey, session: LockSession?
    ) -> CopyOutcome {
        var outcome = CopyOutcome()
        guard case .success(let tree) = scanInventory(vault) else {
            outcome.deferred = true
            return outcome
        }
        // The notes of the whole operation, whichever part they are in.
        let notes = operation.flatMap { $0.record.items }.filter { !$0.isAttachment && $0.mode == .inPlace }.map(\.from)
        for mark in operation {
            let existing = Set(mark.existingTargets)
            for item in mark.record.items where item.mode == .copy && !existing.contains(item.to) {
                guard AttachmentProtection.regularFile(vault, item.from) != nil,
                    let plainCopy = LockedAttachment.plainPath(of: item.to)
                else { continue }
                let copyName = VaultPath.name(of: plainCopy)
                // Whether the copy on disk is the one the interrupted run wrote and checked (the journal remembers how
                // it looked).
                let witnessed = mark.published?[item.to].map { $0 == stampOf(item.to, vault: vault) } ?? false
                let proof = CopyProof(key: key, session: session, witnessed: witnessed)
                guard makeCopy(item, copyName: copyName, vault: vault, proof: proof, into: &outcome) else { continue }
                for note in notes where AttachmentProtection.regularFile(vault, note) != nil {
                    // A note that cannot be redirected keeps pointing to the readable original: reported.
                    let renames = [item.from: copyName]
                    if AttachmentProtection.redirectLinks(vault: vault, tree: tree, note: note, renames: renames) {
                        outcome.changed = true
                    } else {
                        outcome.readable.insert(item.from)
                    }
                }
            }
        }
        return outcome
    }

    /// What a copy left by the interrupted run is checked with: the key, the unlocked notes (to compare the content),
    /// and whether the journal saw it written.
    struct CopyProof {
        let key: LockPublicKey
        let session: LockSession?
        let witnessed: Bool
    }

    /// The encrypted copy of `item.from` is there and proven (made now, or left by the interrupted run). `false` when
    /// it cannot be had: the original is then reported as readable and no link is redirected to it. A copy left by
    /// the interrupted run is proven by its content when the notes are unlocked, otherwise only by the witness of the
    /// journal (`proof.witnessed`); without either the operation waits until they are unlocked.
    private nonisolated static func makeCopy(
        _ item: LockJournalRecord.Item, copyName: String, vault: Vault,
        proof: CopyProof, into outcome: inout CopyOutcome
    ) -> Bool {
        let (key, session, witnessed) = (proof.key, proof.session, proof.witnessed)
        if let existing = AttachmentProtection.regularFile(vault, item.to) {
            // Written by the interrupted run (it was not there before): a link may point to it only when it is whole.
            guard let bytes = try? Data(contentsOf: existing) else {
                outcome.readable.insert(item.from)
                return false
            }
            if let kid = try? LockedFile.keyID(of: bytes) {
                let original = AttachmentProtection.regularFile(vault, item.from).flatMap { try? Data(contentsOf: $0) }
                if kid == key.kid, session == nil, !witnessed {
                    outcome.deferred = true
                    return false
                }
                let proven = session.map { (try? $0.decrypt(bytes)) == original && original != nil } ?? witnessed
                if kid == key.kid, proven { return true }
                outcome.readable.insert(item.from)
                return false
            }
            // Half written: written again, but only when it is the file the interrupted run left (its stamp is the
            // recorded one); another file may be a newer version of someone else, it stays and is reported.
            guard witnessed, removeFile(existing) else {
                outcome.readable.insert(item.from)
                return false
            }
        }
        let made = AttachmentProtection.encryptFreshCopy(
            vault: vault, path: item.from, copyName: copyName, key: key, session: session)
        switch made {
        case .success:
            outcome.changed = true
            return true
        case .failure:
            outcome.readable.insert(item.from)
            return false
        }
    }

    /// Whether a note of the unlock operation is still encrypted on disk.
    nonisolated static func hasProtectedNote(_ operation: [LockPendingMark], vault: Vault) -> Bool {
        operation.contains { mark in
            mark.record.items.contains { !$0.isAttachment && AttachmentProtection.regularFile(vault, $0.from) != nil }
        }
    }

    /// Whether a note of the operation is plain now: its encrypted source is gone and its plain file is there.
    nonisolated static func hasDecryptedNote(_ operation: [LockPendingMark], vault: Vault) -> Bool {
        operation.contains { mark in
            mark.record.items.contains {
                !$0.isAttachment && AttachmentProtection.regularFile(vault, $0.from) == nil
                    && AttachmentProtection.regularFile(vault, $0.to) != nil
            }
        }
    }
}
