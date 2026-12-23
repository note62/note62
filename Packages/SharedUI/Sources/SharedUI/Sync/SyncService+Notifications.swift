import Foundation
import SyncKit
import VaultKit

extension SyncService {
    /// The server says something changed (or the connection to it is back after an outage): a run follows after a
    /// short pause, also while the service backs off after a failure that can pass by itself (the server is
    /// reachable, or the retry would only come later). A notification carries no data: the run finds out what
    /// changed the usual way.
    func remoteDidChange() {
        guard started, account.isEnabled, failure?.retriesAutomatically ?? true else { return }
        if isRunning {
            rerunRequested = true
            return
        }
        // A stream of notifications must not push the run away for ever: the pause counts from the first change no
        // run has taken yet and is capped like that of the changes in the vault, and a run that is already planned
        // to start sooner stays.
        let now = ContinuousClock.now
        let first = firstPendingChange ?? now
        firstPendingChange = first
        let delay = max(Duration.zero, min(schedule.notifyDelay, schedule.maxDebounce - (now - first)))
        if let planned = nextRun, planned <= clock().addingTimeInterval(delay.seconds) { return }
        arm(after: delay)
    }

    /// Opens the connection for the notifications of the server (when it offers them) for as long as this account
    /// lives. A new account or new secrets start it again. Nothing is started while the secrets cannot be trusted
    /// to belong to the account.
    func startNotifier() {
        notifierTask?.cancel()
        notifierTask = nil
        guard started, account.isEnabled, account.isTested, reconfiguring == 0, !secretsUntrusted else { return }
        let current = generation
        let account = account
        let vault = vault
        let backend = backend
        // The service is captured weakly here, not in the task: a task that holds it would keep it alive for as long
        // as it listens.
        let changed: @Sendable (ChangeNotifier.Event) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, current == self.generation else { return }
                switch event {
                case .changed, .reconnected: self.remoteDidChange()
                case .greeting(let cursor): await self.serverGreeted(cursor, generation: current)
                }
            }
        }
        // The whole of it runs in this one task (also what the notifier does for itself), so that whoever replaces
        // the account can wait until it has really ended (``quiesce()``).
        notifierTask = Task {
            guard let notifier = try? await backend.makeNotifier(account: account, vault: vault),
                !Task.isCancelled
            else { return }
            await notifier.watch(greetings: true, changed)
        }
    }

    /// The server told its cursor at the connection. When it is not the one the last run ended with, something
    /// changed between that run's look at the server and the connection (the greeting itself is no notification),
    /// and a run follows. Not when it is the same one, so a start with nothing new makes one run, not two.
    private func serverGreeted(_ cursor: String, generation current: Int) async {
        while isRunning, let running = runTask {
            await running.value
            guard current == generation else { return }
        }
        guard current == generation, let synced = syncedCursor, synced != cursor else { return }
        remoteDidChange()
    }
}
