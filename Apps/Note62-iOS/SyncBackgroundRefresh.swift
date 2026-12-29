import BackgroundTasks
import SharedUI
import SwiftUI

/// The synchronization in the background (docs/06): a `BGAppRefreshTask`. The system decides whether and when it
/// runs, so nothing here promises a frequency. The task opens the vault the user used last with a model of its own
/// (the scenes keep theirs), lets the service run once and stops at the latest when the system says the time is up.
@MainActor
enum SyncBackgroundRefresh {
    /// Also in the permitted identifiers of `Info.plist`.
    static let identifier = "com.note62.app.sync-refresh"
    /// The earliest start the app asks for; the system may choose a later one.
    static let earliestStart: TimeInterval = 15 * 60

    /// Registers the handler. Has to happen before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated { handle(task) }
        }
    }

    /// Asks for the next refresh (only when the synchronization of the open vault is on). A request replaces the
    /// earlier one of the same identifier.
    static func schedule(for session: VaultSession?) {
        let waiting = !TaskNotifications.service.unsentVaults.isEmpty
        guard waiting || session?.sync?.isEnabled == true else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: earliestStart)
        // Refused in the simulator and when the user turned the refresh of the app off: nothing to do about it.
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGTask) {
        let run = Run(task: task)
        task.expirationHandler = { MainActor.assumeIsolated { run.expire() } }
        run.start()
    }

    /// One execution of the task. Every way out (done, failed, no vault, expired at any `await`) goes through
    /// ``finish(success:)``, which completes the task exactly once and leaves no work of this task behind.
    @MainActor
    private final class Run {
        private let task: BGTask
        private let model = AppModelFactory.make()
        /// The model of another vault whose change is being sent.
        private var other: AppModel?
        private var work: Task<Void, Never>?
        private var finished = false

        init(task: BGTask) {
            self.task = task
        }

        func start() {
            work = Task {
                await model.restoreLastVault()
                // Expired while the vault was opening: the model has dropped the open, nothing is left to run.
                guard !finished, !Task.isCancelled else { return }
                let session = model.session
                SyncBackgroundRefresh.schedule(for: session)
                // What was shared meanwhile goes into the vault before it is synchronized.
                await ShareTakeover.run(session, isActive: false)
                // So does what was checked in the widget; the window says what could not be written.
                TaskCheckNotice.shared.add(await TaskCheckTakeover.run(session))
                await IntentTakeover.run()
                guard !finished, !Task.isCancelled else { return }
                await sendWaitingChanges(except: session?.vault.id)
                guard !finished, !Task.isCancelled else { return }
                guard let service = session?.sync, service.isEnabled else { return finish(success: true) }
                if let session { await TaskNotifications.service.synchronize(session) }
                // Expired while the run was going: `expire()` has finished the task and interrupted the run.
                guard !finished, !Task.isCancelled else { return }
                // Another device may have changed the tasks.
                if let session { await TaskNotifications.service.replanFromDisk(adding: session) }
                guard !finished, !Task.isCancelled else { return }
                finish(success: service.failure == nil)
            }
        }

        /// A button of a notification changed a task of another vault and the change has not been sent.
        private func sendWaitingChanges(except current: UUID?) async {
            let notifications = TaskNotifications.service
            for vaultID in notifications.unsentVaults where vaultID != current {
                guard !finished, !Task.isCancelled else { return }
                let model = AppModelFactory.make()
                model.remembersOpenedVaults = false
                other = model
                if await model.open(recentID: vaultID), let session = model.session {
                    await notifications.send(session)
                    await notifications.replanFromDisk(adding: session)
                } else if !model.recents.contains(where: { $0.id == vaultID }) {
                    notifications.forgetUnsent(vaultID)
                }
                model.shutdown()
                other = nil
            }
        }

        /// The time is up. The run is cancelled even when a scene keeps the service attached (the scene is not
        /// stopped in the background, so letting go of this session would not stop it); the service stays started
        /// and the foreground can run it again. Does nothing after the task has finished: a run that is going by
        /// then is not ours.
        func expire() {
            guard !finished else { return }
            work?.cancel()
            // The session of this task, also while it is still starting (its start has begun the first run).
            model.session?.sync?.interruptRun()
            other?.session?.sync?.interruptRun()
            finish(success: false)
        }

        private func finish(success: Bool) {
            guard !finished else { return }
            finished = true
            model.shutdown()
            other?.shutdown()
            task.setTaskCompleted(success: success)
        }
    }
}
