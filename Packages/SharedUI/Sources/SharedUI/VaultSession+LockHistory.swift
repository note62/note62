import Foundation

extension VaultSession {
    /// The attachments that only the locked notes use (a diagram file, a CSV file) keep saved versions of the editor
    /// as the notes do. Their editor is settled (closed) first, so the last save is in the history; then the versions
    /// are forgotten, before the first file is encrypted. When that cannot be done the locking is refused, and the
    /// editor that was closed is shown again: a lock that reported success must not leave their plain text behind.
    func closeAndProtectHistory(ofAttachments paths: [String]) async throws -> String? {
        let closed = try closeOpenNote(in: paths)
        do { try await protectHistory(ofAttachments: paths) } catch {
            if let closed { startOpening(closed) }
            throw error
        }
        return closed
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
