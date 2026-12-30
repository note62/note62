import Foundation
import SyncKit
import VaultKit
import os

/// What the service learned about the shared ID of its vault (#1008, `docs/06-sync.md`, "Sdílené ID vaultu").
struct SharedIDWatch {
    /// The server's ID when it differs from the local one.
    var server: UUID?
    /// The last answer of the resolver, so the log says a change once and not after every run.
    var lastOutcome: SharedVaultID.Outcome?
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

    func noteServerVaultID(_ outcome: SharedVaultID.Outcome?, failure: String? = nil) {
        if let failure { VaultIDLog.log.error("resolver: no answer from the server (\(failure, privacy: .public))") }
        // The vault takes the server's ID only once everything is here: the account another folder has under that ID
        // knows nothing about the first download of this one. The run that completes it reports the ID again.
        guard !isInitialDownloadPending else { return }
        guard case .differs(let server) = outcome, server != vault.id else {
            if let outcome, outcome != sharedID.lastOutcome {
                VaultIDLog.log.info("resolver: \(VaultIDLog.name(outcome), privacy: .public)")
            }
            sharedID.lastOutcome = outcome
            if outcome == .same { vaultIDAdoptionIssue = nil }
            return
        }
        if outcome != sharedID.lastOutcome { VaultIDLog.log.info("resolver: found another ID on the server") }
        sharedID.lastOutcome = outcome
        sharedID.server = server
        sharedID.handlers.removeAll { $0.owner.object == nil }
        if sharedID.handlers.isEmpty { reportVaultIDAdoption(.waiting(.noWindow)) }
        for entry in sharedID.handlers { entry.handler(server) }
    }

    /// Records why the vault did not take the server's ID (shown in the popover) and logs it under `vault-id`.
    func reportVaultIDAdoption(_ issue: VaultIDAdoptionIssue) {
        if issue != vaultIDAdoptionIssue {
            switch issue {
            case .waiting(let wait): VaultIDLog.log.notice("adoption deferred: \(wait.rawValue, privacy: .public)")
            case .failed(let reason): VaultIDLog.log.error("adoption refused: \(reason, privacy: .public)")
            }
        }
        vaultIDAdoptionIssue = issue
    }
}

/// Why the open vault has not taken the ID its server has (#1026, `docs/06-sync.md`, "Sdílené ID vaultu"). Never
/// silent: the sync popover shows it and the log (category `vault-id`) has it. Every one is tried again after the
/// next run.
public enum VaultIDAdoptionIssue: Equatable, Sendable {
    /// The adoption waits for the window to be free of what holds it.
    case waiting(VaultIDAdoptionWait)
    /// The adoption failed; the reason is the kind of error, never a path or a name.
    case failed(reason: String)
}

/// What an adoption of the server's ID waits for.
public enum VaultIDAdoptionWait: String, Sendable {
    /// Another window uses the synchronization of the vault, or an adoption runs in another window.
    case otherWindow
    /// Another window has a folder with the server's ID open.
    case idInUse
    /// Typed text could not be saved yet.
    case unsavedText
    /// The vault is not among the remembered vaults (nothing to open it again with).
    case notRemembered
    /// No window of the vault watches the ID (the synchronization runs without one).
    case noWindow
}

/// The log of the shared vault ID: decisions of the resolver and of the adoption, no paths, names or IDs.
enum VaultIDLog {
    static let log = Logger(subsystem: "app.note62", category: "vault-id")

    static func name(_ outcome: SharedVaultID.Outcome) -> String {
        switch outcome {
        case .same: "the server has this ID"
        case .published: "the server had no ID; this one was written"
        case .differs: "found another ID on the server"
        case .unshared: "the server has no ID and cannot create one exclusively; nothing written"
        }
    }
}
