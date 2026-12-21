import Foundation
import SyncKit
import VaultKit

/// What the service learned about the shared ID of its vault (#1008, `docs/06-sync.md`, "Sdílené ID vaultu").
struct SharedIDWatch {
    /// The server's ID when it differs from the local one.
    var server: UUID?
    /// Who adopts it (the app, ``AppModel``).
    var handler: (@MainActor (UUID) -> Void)?
}

extension SyncService {
    /// The ID the server has for the vault when it differs from the local one: the vault is to adopt it
    /// (`VaultIDAdoption`). `nil` while the IDs are the same or nothing is known yet.
    public var serverVaultID: UUID? { sharedID.server }

    /// Called after every successful run that found another ID on the server. The run itself is not affected: the
    /// content is the same vault, and the state, the history and the account move with the adoption.
    public var onServerVaultID: (@MainActor (UUID) -> Void)? {
        get { sharedID.handler }
        set { sharedID.handler = newValue }
    }

    /// Whether exactly one session (window) uses the service: only then can the app close it for the adoption.
    public var isUsedByOneSession: Bool { attachments == 1 }

    /// Returns when the last run of the vault has let go of the state and the files (after ``stop()``).
    public func waitForLastRun() async {
        await Self.lastRuns[vault.id]?.value
    }

    func noteServerVaultID(_ outcome: SharedVaultID.Outcome?) {
        guard case .differs(let server) = outcome, server != vault.id else { return }
        sharedID.server = server
        sharedID.handler?(server)
    }
}
