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

    /// Whether a window of this device has a vault with the ID `id` open (or is opening one): the service of that
    /// ID is attached, or a session that is not stopped watches it.
    static func isInUse(_ id: UUID) -> Bool {
        sharedServices.contains { service in
            service.vault.id == id
                && (service.attachments > 0
                    || service.sharedID.handlers.contains { ($0.owner.object as? VaultSession)?.isStopped == false })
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
