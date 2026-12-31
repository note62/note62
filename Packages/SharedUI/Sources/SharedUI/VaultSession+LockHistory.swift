import Foundation
import VaultKit

extension VaultSession {
    /// Whether the readable text of `path` may go to the version history now: the note is there, it is not protected and
    /// nothing locks, moves or deletes it. Asked again after every waiting, on the main actor right before the write is
    /// registered (``SaveVersionRecorder/tracked(_:_:)``): a locking that begins later waits for it and forgets it.
    func mayKeepReadableVersion(of path: String) -> Bool {
        let files = FileManager.default
        guard !isLockedPath(path), busyError(for: path) == nil, let url = try? vault.url(for: path) else {
            return false
        }
        return files.fileExists(atPath: url.path) && !files.fileExists(atPath: url.path + Vault.lockedSuffix)
    }

    /// The attachments that only the locked notes use (a diagram file, a CSV file) keep saved versions of the editor
    /// as the notes do. Their editor is settled (closed) first, so the last save is in the history; then they are held
    /// like the notes, and the versions are forgotten, before the first file is encrypted. When that cannot be done the
    /// locking is refused, the hold of the attachments ends and the editor that was closed is shown again: a lock that
    /// reported success must not leave their plain text behind. Returns all held paths and the closed editor.
    func closeAndHoldAttachments(
        of plan: AttachmentProtectionPlan, besides notes: Set<String>
    ) async throws -> (held: Set<String>, closed: String?) {
        let closed = try closeOpenNote(in: plan.exclusive)
        let held = holdExclusiveAttachments(of: plan, besides: notes)
        let gate = vault.lockGate
        do {
            await OffMain.job { gate.waitForWriters(of: held) }.value
            try await protectHistory(ofAttachments: plan.exclusive)
        } catch {
            gate.end(held.subtracting(notes))
            if let closed { startOpening(closed) }
            throw error
        }
        return (held, closed)
    }

    /// Forgets the saved versions of attachments that are about to be encrypted with their notes.
    func protectHistory(ofAttachments paths: [String]) async throws {
        guard let directory = versionHistoryDirectory, !paths.isEmpty else { return }
        let recorder = SaveVersionRecorder(directory: directory, deviceName: SyncServices.deviceName())
        do { try await recorder.forgetVersions(of: paths) } catch {
            throw NoteLockFailure.failed("the version history of the attachments cannot be cleaned")
        }
    }
}
