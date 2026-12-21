import Foundation
import SyncKit
import VaultKit

/// What the actions of the conflict window wait for (state of ``SyncService``, see `withConflictEngine`).
struct ConflictQueue {
    /// Actions that wait for their turn or run now.
    var actions = 0
    /// An action runs now (the others wait in `waiters`).
    var isRunning = false
    var waiters: [CheckedContinuation<Void, Never>] = []
    /// Whoever replaces the account waits here until the last action has ended.
    var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// A run was asked for while actions were going on: it starts when the last one ends.
    var runDeferred = false
    /// ... and one of the requests had the confirmation of a deletion that looked like a failure.
    var deferredMassDeletion = false
}

extension SyncService {
    /// Runs `body` with the engine for an action of the conflict window (list, detail, resolve, undo).
    ///
    /// The engine works on one state and the files of the vault, so a run and an action must never overlap (the
    /// engine itself would answer `SyncError.alreadyRunning` to the run, which the user would see as a failure):
    /// the action waits for the run in progress without cancelling it, runs alone (actions go one after another)
    /// and no run starts meanwhile; a run that was asked for in between starts afterwards. The engine is taken
    /// when the action's turn comes, never kept across a pause, and whoever replaces the account (`quiesce`)
    /// waits for the actions too, so no action works on an engine that was thrown away.
    public func withConflictEngine<T: Sendable>(_ body: @Sendable (SyncEngine) async throws -> T) async throws -> T {
        try checkConflictAccess()
        conflictQueue.actions += 1
        defer { finishConflictAction() }
        if conflictQueue.isRunning {
            await withCheckedContinuation { conflictQueue.waiters.append($0) }
        } else {
            conflictQueue.isRunning = true
        }
        defer {
            if conflictQueue.waiters.isEmpty {
                conflictQueue.isRunning = false
            } else {
                conflictQueue.waiters.removeFirst().resume()
            }
        }
        try checkConflictAccess()
        // A run in progress finishes first; none starts while this action is counted.
        await Self.lastRuns[vault.id]?.value
        try checkConflictAccess()
        return try await body(try await currentEngine())
    }

    /// The conflict window settled or reloaded conflicts: the pill shows the new count.
    public func conflictsDidChange(open count: Int) { if account.isEnabled { openConflicts = count } }

    /// Nothing for the window to work with: stopped, off, secrets that may not belong to the account (those do not
    /// pass), or the account is being replaced just now (transient: the window waits and repeats).
    private func checkConflictAccess() throws {
        guard started, account.isEnabled, !secretsUntrusted else { throw SyncSetupError.missingCredentials }
        guard reconfiguring == 0 else { throw ConflictError.busy }
    }

    private func currentEngine() async throws -> SyncEngine {
        if let engine { return engine }
        return try await engine(allowMassDeletion: false, generation: generation)
    }

    private func finishConflictAction() {
        conflictQueue.actions -= 1
        guard conflictQueue.actions == 0 else { return }
        let waiting = conflictQueue.idleWaiters
        conflictQueue.idleWaiters = []
        for waiter in waiting { waiter.resume() }
        if conflictQueue.runDeferred {
            conflictQueue.runDeferred = false
            let confirmed = conflictQueue.deferredMassDeletion
            conflictQueue.deferredMassDeletion = false
            startRun(allowMassDeletion: confirmed)
        }
    }

    /// Returns when no action of the conflict window is going on (the account is being replaced).
    func waitForConflictActions() async {
        guard conflictQueue.actions > 0 else { return }
        await withCheckedContinuation { conflictQueue.idleWaiters.append($0) }
    }
}

extension SyncService {
    /// Whether a change of the vault is one that is synchronized (the app's own files and the trash are not).
    static func isSynchronized(_ change: VaultChange) -> Bool {
        switch change {
        case .rescan: return true
        case .changed(let path), .subtreeChanged(let path):
            return !(path == ".note62" || path.hasPrefix(".note62/") || path == ".trash" || path.hasPrefix(".trash/"))
        }
    }

    /// The conflicts that still wait for the user. The popover tells the user to delete the version they do not
    /// need; a conflict of which either file is gone was resolved by hand, so it is closed here (both files stay as
    /// they are, nothing is moved), or the pill would show it for ever.
    func openConflictCount(of engine: SyncEngine) async -> Int? {
        guard let open = try? await engine.conflicts() else { return nil }
        let root = vault.rootURL
        var remaining = open.count
        for conflict in open {
            let both = [conflict.path, conflict.copyPath].allSatisfy {
                FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
            }
            if !both, (try? await engine.resolve(conflict.id, with: .keepBoth)) != nil { remaining -= 1 }
        }
        return remaining
    }
}
