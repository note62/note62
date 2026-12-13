import Foundation

extension SyncService {
    /// The time of a background refresh is up: the run in progress is cancelled although other sessions of the vault
    /// (a scene that stays alive in the background) keep the service attached, which ``detach()`` alone would not
    /// stop. The service stays started, so a run in the foreground can follow: it waits for the cancelled run to let
    /// go of the state (`lastRuns`) like after any other cancellation, and starts with a new engine.
    ///
    /// Returns at once; the cancelled run ends by itself. Nothing is planned: the next run comes with the return to
    /// the foreground (``appDidBecomeActive()``), a change in the vault or "Sync Now".
    public func interruptRun() {
        guard started, isRunning else { return }
        // What the cancelled run produces (a result, a freshly built engine) belongs to a generation that is gone.
        generation += 1
        timer?.cancel()
        timer = nil
        runTask?.cancel()
        runTask = nil
        engine = nil
        syncedCursor = nil
        isRunning = false
        rerunRequested = false
        firstPendingChange = nil
        nextRun = nil
        // The notifier ignores the events of an older generation: it listens again.
        startNotifier()
    }
}
