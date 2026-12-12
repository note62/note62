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
    /// lives. A new account or new secrets start it again.
    func startNotifier() {
        notifierTask?.cancel()
        notifierTask = nil
        guard started, account.isEnabled, account.isTested, reconfiguring == 0 else { return }
        let current = generation
        let account = account
        let vault = vault
        let backend = backend
        notifierTask = Task { [weak self] in
            guard let notifier = try? await backend.makeNotifier(account: account, vault: vault),
                !Task.isCancelled
            else { return }
            for await _ in notifier.events() {
                guard let self, current == self.generation, !Task.isCancelled else { return }
                self.remoteDidChange()
            }
        }
    }
}
