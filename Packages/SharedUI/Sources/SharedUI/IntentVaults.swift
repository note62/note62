import Foundation
import VaultKit

extension AppModel {
    /// Opens the remembered vault `id` in this model, made for it, without a window: for an App Intent or a button of a
    /// notification. It does not become the vault used last. Its home page is not opened: a daily note must not be made
    /// because a shortcut looked something up.
    /// - Returns: `nil` when the vault did not open; the model is shut down then.
    public func openWindowless(_ id: UUID) async -> BackgroundVault? {
        remembersOpenedVaults = false
        guard await open(recentID: id, start: .restoreTabs), let session else {
            shutdown()
            return nil
        }
        return BackgroundVault(session: session) { self.shutdown() }
    }
}

/// Gives an App Intent that shows nothing the session of its vault (docs/10, "App Intents"): the one of a window that
/// is ready, else one opened without a window, the way a button of a notification gets it (``TaskNotificationService``).
///
/// The result does not wait for the synchronization. iOS gives an intent 30 seconds, and one that ran out of time after
/// it wrote would look like a failure and be run again. What was written is sent afterwards, then the vault is closed.
/// Intents that follow each other (a shortcut that repeats a step) share the vault that is open for them.
@MainActor
public final class IntentVaults {
    /// A vault that is open for intents only. The window that opens the same vault meanwhile has a session of its own;
    /// both share one synchronization, which stops with the last of them.
    private final class Hold {
        var vault: BackgroundVault?
        var didFail = false
        var isClosed = false
        var users = 0
        /// The sessions that wrote and have not sent it: the one of `vault`, or of a window that was ready sooner.
        var unsent: [VaultSession] = []
        var isFinishing = false
    }

    private let service: TaskNotificationService
    private let open: @MainActor (UUID) async -> BackgroundVault?
    private let attempts: Int
    private let pause: @MainActor () async throws -> Void
    private let finish: @MainActor (@escaping @MainActor () async -> Void) -> Void
    private var holds: [UUID: Hold] = [:]

    /// - Parameters:
    ///   - open: opens a vault that no window shows; without it `openForAction` of the service does.
    ///   - attempts: how many times to look whether the vault is ready, with `pause` between the looks. Together they
    ///     have to stay well below the 30 seconds of the system.
    ///   - finish: runs what is left after the result (the app asks the system for time for it).
    public init(
        service: TaskNotificationService, open: (@MainActor (UUID) async -> BackgroundVault?)? = nil,
        attempts: Int = 100,
        pause: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(150)) },
        finish: @escaping @MainActor (@escaping @MainActor () async -> Void) -> Void
    ) {
        self.service = service
        self.open = open ?? { [service] in await service.openForAction?($0) }
        self.attempts = attempts
        self.pause = pause
        self.finish = finish
    }

    /// Runs `work` in the vault `vaultID`.
    /// - Parameters:
    ///   - needsIndex: `work` looks notes up, so the index has to be settled.
    ///   - writes: `work` changes the vault: the change is saved before the result and sent after it.
    /// - Throws: what `work` throws, ``NoteIntentFailure/noVault`` when the vault does not open,
    ///   ``NoteIntentFailure/indexNotReady`` when it is not ready in time, `CancellationError`. In the last three cases
    ///   `work` has not run.
    public func run<T>(
        in vaultID: UUID, needsIndex: Bool, writes: Bool, _ work: @MainActor (VaultSession) async throws -> T
    ) async throws -> T {
        if let shown = window(of: vaultID, needsIndex: needsIndex) {
            try Task.checkCancellation()
            let result = try await work(shown)
            if writes {
                shown.saveOpenNote()
                finish { [service] in await service.sendWritten(shown) }
            }
            return result
        }
        let hold = hold(vaultID)
        var writer: VaultSession?
        defer { release(hold, vaultID, writer: writer) }
        let session = try await ready(hold, vaultID, needsIndex: needsIndex)
        let result = try await work(session)
        if writes {
            session.saveOpenNote()
            writer = session
        }
        return result
    }

    private func window(of vaultID: UUID, needsIndex: Bool) -> VaultSession? {
        service.session(of: vaultID).flatMap { $0.isReadyForIntent(needsIndex: needsIndex) ? $0 : nil }
    }

    private func ready(_ hold: Hold, _ vaultID: UUID, needsIndex: Bool) async throws -> VaultSession {
        let found = try await NoteIntentWaiting.firstValue(
            attempts: attempts,
            poll: { () -> Result<VaultSession, NoteIntentFailure>? in
                // A window may have opened the vault meanwhile.
                if let shown = window(of: vaultID, needsIndex: needsIndex) { return .success(shown) }
                if hold.didFail { return .failure(.noVault) }
                guard let session = hold.vault?.session, session.isReadyForIntent(needsIndex: needsIndex) else {
                    return nil
                }
                return .success(session)
            }, pause: pause)
        guard let found else { throw NoteIntentFailure.indexNotReady }
        return try found.get()
    }

    private func hold(_ vaultID: UUID) -> Hold {
        if let open = holds[vaultID], !open.didFail {
            open.users += 1
            return open
        }
        let hold = Hold()
        hold.users = 1
        holds[vaultID] = hold
        Task {
            let opened = await open(vaultID)
            // The intent gave up while the vault was opening.
            guard !hold.isClosed else {
                opened?.close()
                return
            }
            hold.vault = opened
            hold.didFail = opened == nil
        }
        return hold
    }

    private func release(_ hold: Hold, _ vaultID: UUID, writer: VaultSession?) {
        hold.users -= 1
        if let writer, !hold.unsent.contains(where: { $0 === writer }) { hold.unsent.append(writer) }
        guard hold.users == 0, !hold.isFinishing else { return }
        hold.isFinishing = true
        finish { [self] in
            while hold.users == 0, !hold.unsent.isEmpty {
                let session = hold.unsent.removeFirst()
                if session === hold.vault?.session {
                    await service.withWindowless(session) { await service.sendWritten(session) }
                } else {
                    await service.sendWritten(session)
                }
            }
            hold.isFinishing = false
            // Another intent took the vault meanwhile: it is closed after that one.
            guard hold.users == 0 else { return }
            hold.isClosed = true
            if holds[vaultID] === hold { holds[vaultID] = nil }
            hold.vault?.close()
        }
    }
}
