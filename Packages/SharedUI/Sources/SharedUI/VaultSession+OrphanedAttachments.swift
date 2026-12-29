import Foundation
import LockKit
import VaultKit

extension VaultSession {
    /// The protected attachments no protected note links to (docs/16): left encrypted when a note of an unlocked
    /// batch could not be read. Empty while any protected note cannot be read, and when the session is locked.
    public func orphanedProtectedAttachments() async -> [String] {
        guard let unlocked = locks.currentSession else { return [] }
        let vault = vault
        let tree = root
        return await OffMain.job {
            AttachmentProtection.planOrphans(vault: vault, tree: tree, session: unlocked).release
        }.value
    }

    /// Decrypts the protected attachments that no protected note links to. Links are read again when the files are
    /// released, so a link added since ``orphanedProtectedAttachments()`` keeps its attachment encrypted.
    @discardableResult
    public func releaseOrphanedAttachments() async throws -> AttachmentProtectionReport {
        guard let unlocked = locks.currentSession else {
            throw locks.state == .notConfigured ? NoteLockFailure.notConfigured : NoteLockFailure.notUnlocked
        }
        await locks.recovery?.value
        let vault = vault
        let tree = root
        let device = lockDeviceID
        let release = await OffMain.job {
            AttachmentProtection.planOrphans(vault: vault, tree: tree, session: unlocked)
        }.value
        guard !release.release.isEmpty else {
            var report = AttachmentProtectionReport()
            report.issues = release.issues
            return report
        }
        // The editor of a file that is decrypted is settled first, as the editor of a note is.
        try settleClosedNotes(in: release.release)
        let sourceEditor = try closeOpenNote(in: release.release)
        let job = await runningTransition {
            await OffMain.job {
                Self.runUnlock(
                    UnlockJobInput(
                        vault: vault, paths: [], release: release.release, owners: [:], issues: release.issues,
                        session: unlocked, device: device))
            }.value
        }
        guard case .done(let outcomes, let attachments) = job else {
            if let sourceEditor { startOpening(sourceEditor) }  // nothing was changed
            throw NoteLockFailure.failed("the transition journal cannot be written")
        }
        return await finish(
            outcomes, attachments: attachments, reopen: sourceEditor, released: release.release
        ).attachments
    }
}

extension VaultSession {
    /// Tabs, favorites and the selection of the files that are readable again follow them to their names.
    func followReleased(_ released: [String]) -> [(String, String)] {
        let moves = released.compactMap { path -> (from: String, to: String)? in
            guard root.item(at: path) == nil, let plain = LockedAttachment.plainPath(of: path),
                root.item(at: plain) != nil
            else { return nil }
            return (path, plain)
        }
        for move in moves {
            for index in tabs.indices { tabs[index].history.replacePath(move.from, with: move.to) }
            if selection.map(VaultPath.normalized) == VaultPath.normalized(move.from) { selection = move.to }
        }
        remapFavorites(moves)
        mergeDuplicateTabs()
        return moves.map { ($0.from, $0.to) }
    }
}
