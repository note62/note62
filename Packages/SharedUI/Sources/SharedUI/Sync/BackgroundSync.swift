import SwiftUI

/// The time the system grants an app that left the foreground (`beginBackgroundTask` on iOS).
@MainActor
public protocol BackgroundTime {
    /// Asks for time. `expired` is called when it is about to run out; the task has to be ended then.
    /// Returns `nil` when the system refuses.
    func begin(expired: @escaping @MainActor () -> Void) -> Int?
    func end(_ task: Int)
}

/// What one window keeps open: its open note to write and the synchronization of its vault.
public struct BackgroundSceneVault {
    let save: @MainActor () -> Void
    let sync: @MainActor () -> SyncService?

    public init(save: @escaping @MainActor () -> Void, sync: @escaping @MainActor () -> SyncService?) {
        self.save = save
        self.sync = sync
    }
}

/// Finishes what the app owes to the server when it leaves the foreground (docs/06): once **every** window is in the
/// background, it asks the system for time, writes the open notes, lets the watcher report them, runs one
/// synchronization of each vault that has something to send and ends the task. A window that comes back ends the
/// task and leaves the synchronization alone; when the time runs out, the run is interrupted and the next one continues.
@MainActor
public final class BackgroundSync {
    private struct Window {
        var phase: ScenePhase
        var vault: BackgroundSceneVault
    }

    private let time: any BackgroundTime
    /// How long the watcher of the vault needs to report what was just written (it polls every 2 s on iOS).
    private let settle: Duration
    private var windows: [UUID: Window] = [:]
    /// All windows are in the background: the work for leaving has been started (or there was none).
    private var away = false
    private(set) var work: Task<Void, Never>?
    private var task: Int?
    private var services: [SyncService] = []

    public init(time: any BackgroundTime, settle: Duration = .seconds(3)) {
        self.time = time
        self.settle = settle
    }

    public func windowChanged(_ id: UUID, phase: ScenePhase, vault: BackgroundSceneVault) {
        windows[id] = Window(phase: phase, vault: vault)
        update()
    }

    public func windowClosed(_ id: UUID) {
        windows[id] = nil
        update()
    }

    private func update() {
        // No window left is no return to the foreground: the work that has been started goes on.
        guard !windows.isEmpty else { return }
        let allAway = windows.values.allSatisfy { $0.phase == .background }
        guard allAway != away else { return }
        away = allAway
        if allAway { leave() } else { finish() }
    }

    private func leave() {
        var found: [SyncService] = []
        for window in windows.values {
            window.vault.save()
            // Windows of one vault share its service: it is run once.
            // A service that has not started yet (the vault is still opening) is left to start by itself.
            guard let service = window.vault.sync(), service.isEnabled, service.started else { continue }
            if !found.contains(where: { $0 === service }) { found.append(service) }
        }
        guard !found.isEmpty else { return }
        // Held until the work ends: a window the system closes meanwhile must not stop the run.
        for service in found { service.attach() }
        services = found
        task = time.begin { [weak self] in self?.expire() }
        work = Task { [weak self, settle] in
            try? await Task.sleep(for: settle)
            for service in found {
                guard !Task.isCancelled else { return }
                await service.sendPendingChanges()
            }
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    private func expire() {
        for service in services { service.interruptRun() }
        finish()
    }

    /// Ends the work and the task; safe to call at any time.
    private func finish() {
        work?.cancel()
        work = nil
        for service in services { service.detach() }
        services = []
        if let task { time.end(task) }
        task = nil
    }
}

extension SyncService {
    /// One run for what has not reached the server yet; nothing when there is nothing to send.
    func sendPendingChanges() async {
        // A run that is going may have looked at the vault before the last change: let it end first.
        if isRunning { await runTask?.value }
        // Files that failed or were left for later may hold changes of this device too.
        let pending = unsentChanges || !failedFiles.isEmpty || !deferredFiles.isEmpty
        guard !Task.isCancelled, pending else { return }
        await syncNow()
    }

    /// Runs until a run that started after this call has ended, so what was written before the call is in it.
    /// - Returns: `false` when it is not known to be on the server (no run, a failure, files that
    ///   failed or were left for a later run).
    public func sendWrittenChanges() async -> Bool {
        guard isEnabled else { return true }
        let before = runCount
        await syncNow()
        // The run that was going may have read the folder before the change.
        if lastCompletedRun <= before { await syncNow() }
        return lastCompletedRun > before && failure == nil && failedFiles.isEmpty && deferredFiles.isEmpty
    }
}
