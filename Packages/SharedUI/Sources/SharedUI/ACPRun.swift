import AgentKit
import Foundation
import Observation
import VaultKit

// The state the panel keeps about an ACP agent (docs/08, "ACP klient"); the use of it is in `AgentPanelModel+ACP`.

/// A running agent: the process, the client and the session of the conversation.
@MainActor
final class ACPRun {
    let id: UUID
    let client: ACPClient
    let launched: ACPLaunchedAgent
    let sessionID: ACPSessionID
    let excludedFolders: [String]
    /// The session was loaded again (`session/load`): the agent has the conversation, so it is not sent as text.
    let isRestored: Bool
    /// The agent announced `promptCapabilities.image`: only then the images of a message go to it.
    let acceptsImages: Bool
    /// The agent announced `promptCapabilities.embeddedContext`: files of a message may go to it with their content.
    let acceptsEmbeddedContext: Bool
    var eventTask: Task<Void, Never>?
    /// The failure of this agent was shown (the turn and the event of the connection both report it).
    var failureShown = false
    /// How many turns the stream has told the end of (`ACPEvent.turnEnded`).
    var endedTurns = 0
    /// The stream of events has ended: nothing more will arrive, so there is nothing to wait for.
    var eventsFinished = false

    init(
        id: UUID, client: ACPClient, launched: ACPLaunchedAgent, sessionID: ACPSessionID,
        excludedFolders: [String], isRestored: Bool = false, acceptsImages: Bool = false,
        acceptsEmbeddedContext: Bool = false
    ) {
        self.id = id
        self.client = client
        self.launched = launched
        self.sessionID = sessionID
        self.excludedFolders = excludedFolders
        self.isRestored = isRestored
        self.acceptsImages = acceptsImages
        self.acceptsEmbeddedContext = acceptsEmbeddedContext
    }
}

/// What the panel keeps about the ACP conversation.
@MainActor @Observable
final class ACPState {
    /// The model and the effort the agent announced (`AgentPanelModel+ACPModel`); the panel shows them.
    var options: [ACPConfigOption] = []
    /// Whether `options` are those of a session (otherwise the panel shows the remembered ones).
    var announced = false
    /// The last change of an option sent to the agent: the next change and the next prompt wait for it.
    var configTask: Task<Void, Never>?
    /// Test hook: awaited after the options of a new session were prepared, before they are announced.
    var optionsGate: (@MainActor () async -> Void)?
    var run: ACPRun?
    /// Test hook: adjusts the configuration of the next client (the grace periods are long).
    var configureClient: ((inout ACPClientConfiguration) -> Void)?
    /// What the panel keeps about a remote agent (see `AgentPanelModel+Remote`).
    var remote = RemotePanelState()
}

/// The result of `operation`, or `nil` when the calling task is cancelled first. The operation is not interrupted: it
/// ends by itself (a request to the agent when the agent answers or is shut down), nobody waits for it any more.
@MainActor
func valueUnlessCancelled<T: Sendable>(_ operation: @escaping @MainActor () async -> T) async -> T? {
    let gate = CancellationGate<T>()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            gate.install(continuation)
            Task { @MainActor in gate.finish(await operation()) }
        }
    } onCancel: {
        gate.finish(nil)
    }
}

/// Resumes the waiter once, by the value or by the cancellation, whichever comes first (in any order with `install`).
private final class CancellationGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var result: T??

    func install(_ waiter: CheckedContinuation<T?, Never>) {
        lock.lock()
        if let result {
            lock.unlock()
            waiter.resume(returning: result)
        } else {
            continuation = waiter
            lock.unlock()
        }
    }

    func finish(_ value: T?) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = .some(value)
        let waiter = continuation
        continuation = nil
        lock.unlock()
        waiter?.resume(returning: value)
    }
}
