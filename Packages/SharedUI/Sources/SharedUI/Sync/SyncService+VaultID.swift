import Foundation
import SyncKit
import VaultKit

/// What the service learned about the shared ID of its vault (#1008, `docs/06-sync.md`, "Sdílené ID vaultu").
struct SharedIDWatch {
    /// The server's ID when it differs from the local one.
    var server: UUID?
    /// Who adopts it: one handler per session of the vault (``AppModel``), as long as the session lives.
    var handlers: [(owner: WeakOwner, handler: @MainActor (UUID) -> Void)] = []

    final class WeakOwner {
        weak var object: AnyObject?
        init(_ object: AnyObject) { self.object = object }
    }
}

extension SyncService {
    /// The ID the server has for the vault when it differs from the local one: the vault is to adopt it
    /// (`VaultIDAdoption`). `nil` while the IDs are the same or nothing is known yet.
    public var serverVaultID: UUID? { sharedID.server }

    /// `handler` is called after every successful run that found another ID on the server, while `owner` (a
    /// session) lives; a later call for the same owner replaces it. Every window of the vault has its own, so the
    /// one that is left adopts the ID when the others are closed. The run itself is not affected: the content is
    /// the same vault, and the state, the history and the account move with the adoption.
    public func watchServerVaultID(owner: AnyObject, _ handler: @escaping @MainActor (UUID) -> Void) {
        sharedID.handlers.removeAll { $0.owner.object == nil || $0.owner.object === owner }
        sharedID.handlers.append((SharedIDWatch.WeakOwner(owner), handler))
    }

    /// Whether `session` is the only window of the vault: no other one uses the service or is about to (every
    /// session watches the ID from its creation, before it attaches). Only then can the app close it for the
    /// adoption.
    func isUsedOnly(by session: VaultSession) -> Bool {
        attachments <= 1
            && sharedID.handlers.allSatisfy { entry in
                guard let owner = entry.owner.object else { return true }
                return owner === session || (owner as? VaultSession)?.isStopped == true
            }
    }

    /// Returns when the last run of the vault has let go of the state and the files (after ``stop()``).
    public func waitForLastRun() async {
        await Self.lastRuns[vault.id]?.value
    }

    func noteServerVaultID(_ outcome: SharedVaultID.Outcome?) {
        guard case .differs(let server) = outcome, server != vault.id else { return }
        sharedID.server = server
        sharedID.handlers.removeAll { $0.owner.object == nil }
        for entry in sharedID.handlers { entry.handler(server) }
    }
}
