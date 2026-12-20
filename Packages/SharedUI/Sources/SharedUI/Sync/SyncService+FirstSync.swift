import Foundation
import SyncKit

/// The first run of a vault found notes on this device and on the server (`docs/06-sync.md`, "První synchronizace").
/// Nothing was transferred; the user chooses with ``SyncService/decideFirstSync(_:)``.
public struct FirstSyncQuestion: Equatable, Sendable {
    /// How many files this device holds (after untouched starter files were removed).
    public var localFiles: Int
    /// How many files the server holds.
    public var remoteFiles: Int

    public init(localFiles: Int, remoteFiles: Int) {
        self.localFiles = localFiles
        self.remoteFiles = remoteFiles
    }

    /// The question a failed run asks, `nil` for any other failure.
    init?(_ error: any Error) {
        guard case SyncError.firstSyncNeedsDecision(let localFiles, let remoteFiles) = error else { return nil }
        self.init(localFiles: localFiles, remoteFiles: remoteFiles)
    }
}

extension SyncService {
    /// Answers ``firstSyncQuestion`` and runs at once with the choice; it applies until a run goes through.
    ///
    /// - ``FirstSyncMode/merge``: both sides are uploaded and downloaded.
    /// - ``FirstSyncMode/useServer``: the notes of this device go to the vault trash, the server's are downloaded.
    /// - ``FirstSyncMode/useThisMac``: the server is overwritten and loses what only it holds, for every device. The
    ///   caller must have asked the user to confirm that; the run passes the mass-deletion safeguard with that
    ///   confirmation.
    ///
    /// ``FirstSyncMode/ask`` withdraws an earlier choice.
    public func decideFirstSync(_ choice: FirstSyncMode) async {
        firstSync.choice = choice == .ask ? nil : choice
        firstSyncQuestion = nil
        guard choice != .ask else { return }
        await syncNow(allowMassDeletion: choice == .useThisMac)
    }

    /// Drops the question and the choice: a run went through, the synchronization was turned off, or the account
    /// changed (a choice made for the old account is no choice for the new one).
    func forgetFirstSync() {
        firstSync.choice = nil
        firstSyncQuestion = nil
    }
}
