import Foundation
import SyncKit
import VaultKit

/// The adoption of the shared vault ID in an ``AppModel`` (#1008).
struct VaultIDAdoptionState {
    var isRunning = false
    /// Vaults whose adoption failed after the vault was closed, with the reason: not tried again until the app
    /// starts again, so the vault is not closed and reopened after every run. A failure before that (the Keychain)
    /// keeps the window and is tried again after the next run.
    var failed: [UUID: String] = [:]
}

/// The open vault adopts the ID its server has (#1008, `docs/06-sync.md`, "Sdílené ID vaultu"): the session is
/// closed, `VaultIDAdoption` (VaultKit) gives the vault the new ID with the app's own steps
/// (``VaultIDAdoptionSupport``), and the vault opens again under it. The notes, the sync state, the history and the
/// sync account keep their place in the support folder, which moves with the ID: no full synchronization follows.
extension AppModel {
    /// The IDs an adoption runs for (the one given up and the one taken), in any window: no window opens a vault
    /// with one of them meanwhile.
    private(set) static var adoptingVaultIDs: Set<UUID> = []
    private static var adoptionWaiters: [CheckedContinuation<Void, Never>] = []
    private static var lastJournalWork: Task<Void, Never>?

    func watchServerVaultID(of session: VaultSession) {
        session.sync?.watchServerVaultID(owner: session) { [weak self, weak session] server in
            guard let self, let session else { return }
            Task { await self.adoptServerVaultID(server, of: session) }
        }
    }

    /// Gives the open vault `session` the ID `to` and opens it again.
    ///
    /// The adoption waits (the next run reports the ID again) while another window uses the synchronization of the
    /// vault, a window has another folder with the ID `to` open (it would share its synchronization), typed text
    /// could not be saved, or the vault is not in the list of remembered vaults (nothing to open it again with). The
    /// secrets are copied while the vault is still open: a Keychain that refuses leaves the window as it is (#1026).
    /// Every wait and failure is shown on the synchronization (``SyncService/vaultIDAdoptionIssue``) and logged.
    /// - Returns: whether the vault was adopted.
    @discardableResult
    func adoptServerVaultID(_ to: UUID, of session: VaultSession) async -> Bool {
        let from = session.vault.id
        guard !vaultIDAdoption.isRunning, self.session === session, from != to, !session.isStopped,
            let sync = session.sync
        else { return false }
        if let reason = vaultIDAdoption.failed[from] {
            // Failed after the vault was closed: not tried again until the app starts again, so a vault is not
            // closed and reopened after every run. The popover keeps saying so.
            sync.reportVaultIDAdoption(.failed(reason: reason))
            return false
        }
        if let wait = adoptionWait(to, of: session, sync: sync) {
            sync.reportVaultIDAdoption(.waiting(wait))
            return false
        }
        guard let syncServices, let applicationSupport, let scope = session.scope,
            let recent = store.recents.first(where: { $0.id == from })
        else {
            sync.reportVaultIDAdoption(.waiting(.notRemembered))
            return false
        }
        vaultIDAdoption.isRunning = true
        // Until the vault has its new ID, no window opens it or another vault with that ID (`open(scope:...)` waits).
        Self.adoptingVaultIDs.formUnion([from, to])
        defer {
            vaultIDAdoption.isRunning = false
            Self.endAdoption(of: [from, to])
        }
        do {
            // Before the journal: whatever ID `vault.json` has after a crash, its secrets are there. Before the
            // vault is closed: what refuses here changes nothing and the window stays.
            try await VaultIDAdoptionSupport.copySecrets(from: from, to: to, sync: syncServices)
            try await agentTokens?.copy(from: from, to: to)
        } catch {
            sync.reportVaultIDAdoption(.failed(reason: SharedVaultID.reason(error)))
            return false
        }
        guard self.session === session, !session.isStopped else { return false }
        // The copies suspended: text typed meanwhile that cannot be saved, or another window, stands in the way now
        // just as before them. The copies stay; the next run makes them again.
        if let wait = adoptionWait(to, of: session, sync: sync, adopting: true) {
            sync.reportVaultIDAdoption(.waiting(wait))
            return false
        }
        let root = session.vault.rootURL
        // A vault that no window shows stays so: no tabs, no home page.
        let start = session.startMode.isWithoutWindow ? VaultStart.withoutWindow : .byHand
        let token = beginOpening()
        // The last run may still be writing the state that moves, and a save its version into the history.
        await sync.waitForLastRun()
        let history = VaultSupportFolders.history(applicationSupport: applicationSupport, vaultID: from)
        if let pending = SharedVersionHistories.existing(directory: history) {
            await SaveVersionRecorder.drain(pending)
        }
        var failure: String?
        do {
            let steps = vaultIDAdoptionSteps(applicationSupport: applicationSupport)
            try await Self.journalWork {
                try VaultIDAdoption.adopt(
                    vaultAt: root, from: from, to: to, applicationSupport: applicationSupport, steps: steps)
            }
            // Whoever asks for the history next gets it in its new folder.
            _ = SharedVersionHistories.existing(directory: history, remove: true)
            VaultIDLog.log.notice("adoption: the vault took the server's ID")
            await didAdoptVaultID(from: from, to: to)
        } catch {
            // Nothing changed, or the journal stays and the next opening completes it.
            failure = SharedVaultID.reason(error)
            vaultIDAdoption.failed[from] = failure
            VaultIDLog.log.error("adoption failed after the vault was closed: \(failure ?? "", privacy: .public)")
        }
        // Before the vault opens again: after a failure it has the old ID still.
        Self.endAdoption(of: [from, to])
        guard token == openRequest else { return failure == nil }
        // The window had to be closed for the move: it opens again either way.
        await open(
            scope: scope, name: recent.name, bookmark: recent.bookmark, welcome: false, token: token, start: start)
        if let failure { self.session?.sync?.reportVaultIDAdoption(.failed(reason: failure)) }
        return failure == nil
    }

    /// What the adoption waits for, `nil` when nothing. `adopting`: this adoption holds both IDs already.
    private func adoptionWait(
        _ to: UUID, of session: VaultSession, sync: SyncService, adopting: Bool = false
    ) -> VaultIDAdoptionWait? {
        let otherAdoption = !adopting && !Self.adoptingVaultIDs.isDisjoint(with: [session.vault.id, to])
        if otherAdoption || !sync.isUsedOnly(by: session) { return .otherWindow }
        if SyncService.isInUse(to) { return .idInUse }
        if session.hasUnsavedText() { return .unsavedText }
        return nil
    }

    /// Completes the adoptions a crash or an unreachable folder left unfinished (journals of `VaultIDAdoption`).
    /// Called before a vault opens, when its folder is reachable; the others wait for their turn.
    func finishPendingVaultIDAdoptions() async {
        guard let applicationSupport else { return }
        let steps = vaultIDAdoptionSteps(applicationSupport: applicationSupport)
        let finished = try? await Self.journalWork { () -> [VaultIDAdoption.Record] in
            let pending = VaultIDAdoption.pending(applicationSupport: applicationSupport)
            guard !pending.isEmpty else { return [] }
            let left = VaultIDAdoption.finishPending(applicationSupport: applicationSupport, steps: steps)
            // A folder that holds another vault now ends its journal too, but that vault did not adopt anything.
            return pending.filter { !left.contains($0) && $0.hasNewIDInVault }
        }
        for record in finished ?? [] { await didAdoptVaultID(from: record.from, to: record.to) }
    }

    /// Waits while an adoption runs for the vault `id` in any window.
    static func waitForAdoption(of id: UUID) async {
        while adoptingVaultIDs.contains(id) {
            await withCheckedContinuation { adoptionWaiters.append($0) }
        }
    }

    private static func endAdoption(of ids: Set<UUID>) {
        guard !adoptingVaultIDs.isDisjoint(with: ids) else { return }
        adoptingVaultIDs.subtract(ids)
        let waiters = adoptionWaiters
        adoptionWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Runs `work` off the main thread after the journal work started before it, in any window: an adoption and the
    /// completion of unfinished ones never handle the same journal at once.
    private static func journalWork<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let previous = lastJournalWork
        let task = Task.detached { () throws -> T in
            await previous?.value
            return try work()
        }
        lastJournalWork = Task.detached { _ = try? await task.value }
        return try await task.value
    }

    private func vaultIDAdoptionSteps(applicationSupport: URL) -> [VaultIDAdoption.Step] {
        [
            VaultIDAdoptionSupport.defaultsStep(defaults),
            VaultIDAdoptionSupport.indexStep(applicationSupport: applicationSupport),
            vaultIDStep,
        ]
    }

    /// What follows a finished adoption: the old ID is gone from the remembered vaults and from the Keychain, and
    /// from the system search (its entries come again under the new ID).
    private func didAdoptVaultID(from: UUID, to: UUID) async {
        store.recents = RecentVault.replacingID(from, with: to, in: store.recents)
        if store.lastVaultID == from { store.lastVaultID = to }
        refreshRecents()
        if let syncServices { await VaultIDAdoptionSupport.removeSecrets(of: from, sync: syncServices) }
        await agentTokens?.remove(of: from, adoptedAs: to)
        vaultsDidBecomeUnavailable([from])
    }
}
