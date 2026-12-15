import Foundation
import IndexKit
import LockKit
import VaultKit

// Which `rewrite` records a locked note has applied already (docs/16): the stamps are keyed by the path of the note at
// the time they were written, so a move of the note or of its folder has to be followed, and a note that became
// locked after a record was written has the record in its text already.

extension DeferredRewriteJob {
    /// The steps whose records are in the locked note `path` already, by the hash of its encrypted file. A stamp
    /// counts only when the file is the one it describes (`LockRewriteStamp.isApplied`); a file that is neither the
    /// one that was read nor the one that was written (another device edited it) is not known to have the record.
    func appliedSteps(of path: String, hash: String) -> Set<Int> {
        let plain = path.hasSuffix(Vault.lockedSuffix) ? String(path.dropLast(Vault.lockedSuffix.count)) : path
        return Set(
            stepIDs.indices.filter { index in
                guard let byPath = progress[stepIDs[index]] else { return false }
                return stampPaths(of: plain, forStep: index).contains { candidate in
                    byPath[candidate + Vault.lockedSuffix]?.contains { $0.isApplied(toNoteWithHash: hash) } == true
                }
            })
    }

    /// The paths the note had when the record of `step` was applied: its path now and what the later moves (the
    /// records after it) turn into it when followed backwards. The stamp may have been written at any point between.
    func stampPaths(of plain: String, forStep step: Int) -> Set<String> {
        Self.stampPaths(of: plain, forStep: step, steps: steps)
    }

    /// `stampPaths(of:forStep:)` over the moves `steps` of the records in their order.
    static func stampPaths(
        of plain: String, forStep step: Int, steps: [[DeferredLinkRewriter.Move]]
    ) -> Set<String> {
        var paths: Set<String> = [plain]
        var index = steps.count - 1
        while index > step {
            for move in steps[index] {
                for path in paths where VaultPath.isDescendant(path, of: move.to) {
                    let rest = VaultPath.components(path).dropFirst(VaultPath.components(move.to).count)
                    paths.insert(([move.from] + rest).joined(separator: "/"))
                }
            }
            index -= 1
        }
        return paths
    }
}

extension VaultSession {
    /// What a save of a locked note in the editor calls before it replaces the file: the records that the old file
    /// had stay applied in the new one (the text only changed where the user edited it). Without it the stamps would
    /// point at the replaced file and the next pass would replay the records on the edited text (with names that
    /// collide, an updated link would be redirected). A failure is a failure of the save.
    func rewriteProgressCarrier() -> @Sendable (_ oldHash: String, _ new: Data) throws -> Void {
        let (journal, device) = (lockJournal, lockDeviceID)
        return { oldHash, new in
            try journal.carryRewriteProgress(from: oldHash, to: LockRewriteStamp.hash(of: new), device: device)
        }
    }

    /// Stamps an encrypted file made from the editor's version (a conflict copy of a locked note, or the note written
    /// again after its file was deleted) with the records that version had applied, so that a pass does not replay
    /// them on its text a second time. The stamps hold for that file only (like those of a new note).
    func rewriteProgressCopier() -> @Sendable (_ applied: [String], _ copy: Data, _ copyPath: String) throws -> Void {
        let (journal, device) = (lockJournal, lockDeviceID)
        return { applied, copy, copyPath in
            let hash = LockRewriteStamp.hash(of: copy)
            var entries: [String: [String: LockRewriteStamp]] = [:]
            for record in applied {
                entries[record] = [copyPath: LockRewriteStamp(before: "new", after: hash)]
            }
            if !entries.isEmpty { try journal.recordRewriteProgress(entries, device: device) }
        }
    }

    /// The rewrite records a locked file has applied, by the hash of the file (what its stamps say now).
    func rewritesAppliedLookup() -> @Sendable (_ hash: String, _ path: String) -> [String] {
        let journal = lockJournal
        return { hash, path in
            // The unchanged stamps are keyed by the path the note had then: later moves are followed backwards.
            let records = journal.records().filter { $0.kind == .rewrite }
            let steps = records.map { $0.rewrites.map { DeferredLinkRewriter.Move(from: $0.from, to: $0.to) } }
            let index = Dictionary(records.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            let plain = path.hasSuffix(Vault.lockedSuffix) ? String(path.dropLast(Vault.lockedSuffix.count)) : path
            return journal.rewritesApplied(toFileWithHash: hash) { record in
                guard let step = index[record] else { return [path] }
                let paths = DeferredRewriteJob.stampPaths(of: plain, forStep: step, steps: steps)
                return Set(paths.map { $0 + Vault.lockedSuffix })
            }
        }
    }

    /// The rewrite records that exist now: a locked note that is created from now on is written against the vault after
    /// them, so they are stamped as included in it (`nil` when there are none). When a record cannot be read, the
    /// stamping fails: a note without the stamp of a record that comes back later would get its older moves.
    func rewriteInclusion() -> RewriteInclusion? {
        guard let records = lockJournal.recordsIfComplete() else {
            return RewriteInclusion(journal: lockJournal, device: lockDeviceID, ids: nil)
        }
        let ids = records.filter { $0.kind == .rewrite }.map(\.id)
        return ids.isEmpty ? nil : RewriteInclusion(journal: lockJournal, device: lockDeviceID, ids: ids)
    }

    /// Whether the progress can be written now (the acknowledgement file is written again as it is). True when there
    /// is no `rewrite` record, so nothing would have to be stamped.
    func canRecordRewriteProgress() -> Bool {
        guard let records = lockJournal.recordsIfComplete() else { return false }  // a record that cannot be read
        guard records.contains(where: { $0.kind == .rewrite }) else { return true }
        return (try? lockJournal.recordRewriteProgress([:], device: lockDeviceID)) != nil
    }

    /// A note that was plain until now already has the text that every existing record produces (the links of plain
    /// notes are rewritten at once): it is stamped as looked at, so the pass does not replay the older records on it.
    func markRewritesIncluded(inLockedNotes lockedPaths: [String]) {
        let ids = lockJournal.records().filter { $0.kind == .rewrite }.map(\.id)
        guard !ids.isEmpty else { return }
        var entries: [String: [String: LockRewriteStamp]] = [:]
        for locked in lockedPaths {
            guard let url = try? vault.url(for: locked), let data = try? Data(contentsOf: url) else { continue }
            let hash = LockRewriteStamp.hash(of: data)
            for id in ids { entries[id, default: [:]][locked] = LockRewriteStamp(before: hash, after: hash) }
        }
        if !entries.isEmpty { try? lockJournal.recordRewriteProgress(entries, device: lockDeviceID) }
    }
}

/// The rewrite records that a newly created locked note already includes: taken on the main actor before the note is
/// written, so a record that a rename adds meanwhile is not among them and is replayed on the note (docs/16).
struct RewriteInclusion: Sendable {
    let journal: LockJournalStorage
    let device: String
    /// `nil`: the journal could not be read whole, so which records the note includes is not known.
    let ids: [String]?

    /// Stamps the encrypted `data` at `path` as having every record. Called before the file is created. The stamp is
    /// bound to this file (no "before", which is not a hash): an "unchanged" stamp (before == after) would hold for any
    /// file, also another one that takes the path when the exclusive creation fails.
    /// Throws when the stamps cannot be written: the note is not created then (its links would be taken for
    /// original ones and rewritten by the older records).
    func stamp(_ data: Data, at path: String) throws {
        guard let ids else { throw LockError.io("the lock journal cannot be read") }
        let stamp = LockRewriteStamp(before: "new", after: LockRewriteStamp.hash(of: data))
        var entries: [String: [String: LockRewriteStamp]] = [:]
        for id in ids { entries[id] = [path: stamp] }
        try journal.recordRewriteProgress(entries, device: device)
    }
}
