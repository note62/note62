import AgentKit
import Foundation
import Observation

/// Why a remote agent cannot be used, worded for the panel (docs/08, "Vzdálení agenti"). The cases carry codes only:
/// nothing here can hold the token.
public enum RemoteAgentIssue: Equatable, Sendable {
    /// The stored address is not valid any more (a hand-edited file).
    case invalidAddress(ACPRemoteAddressError)
    /// The server did not let the client in: no token, a refused token (also one that was revoked while the
    /// conversation was open).
    case authentication(ACPRemoteAuthFailure)
    /// The server answers, but offers no agent at this address (`404`: a wrong address, or the server has no agent
    /// configured).
    case notOffered
    /// The server cannot enforce the permission level and the excluded folders, because its agent is not isolated.
    case notIsolated
    /// The server speaks another version of the protocol (`unsupportedProtocol`, `426`).
    case incompatible
    /// The server accepted the connection but could not start the agent (close code 4500).
    case agentNotStarted
    /// Any other reason a connection was not made.
    case failure(ACPRemoteFailure)
    /// The connection of a conversation that was running broke: the next message connects again.
    case sessionEnded
    /// The address or the agent of the settings changed while a connection was open: the next message connects to the new one.
    case settingsChanged
    /// What was edited could not be synchronized, so the server would work with an older copy (it never refreshes it).
    case notSynchronized

    public init(_ failure: ACPRemoteFailure) {
        switch failure {
        case .rejected(status: 404): self = .notOffered
        case .rejected(status: 426), .unsupportedProtocol: self = .incompatible
        case .missingCapabilities: self = .notIsolated
        case .closed(code: 4_500): self = .agentNotStarted
        default: self = .failure(failure)
        }
    }

    /// The reason an `open()` of the link failed; `nil` when the link was only closed.
    init?(_ error: any Error) {
        switch error as? ACPRemoteLinkError {
        case .authenticationFailed(let reason)?: self = .authentication(reason)
        case .failed(let reason)?: self.init(reason)
        case .ended?, nil: return nil
        }
    }

    /// Whether sending the message again can help without the person changing anything else: a connection that was
    /// lost, a start that failed for a moment, a synchronization that did not go through. What the settings have to
    /// mend (the address, the token) or the server cannot do (no isolation, another protocol) it cannot.
    var allowsRetry: Bool {
        switch self {
        case .sessionEnded, .settingsChanged, .notSynchronized, .agentNotStarted, .failure: true
        case .invalidAddress, .authentication, .notOffered, .notIsolated, .incompatible: false
        }
    }

    /// Whether the person can mend it in the settings (the address, the token): the panel then offers them.
    public var needsSettings: Bool {
        switch self {
        case .invalidAddress, .authentication, .notOffered: true
        case .notIsolated, .incompatible, .agentNotStarted, .failure, .sessionEnded, .settingsChanged, .notSynchronized:
            false
        }
    }
}

/// The state of the connection to the remote agent of the conversation, as the panel shows it (`ACPRemoteState` of
/// AgentKit, with the failures sorted into what the person can do about them).
public enum RemoteAgentStatus: Equatable, Sendable {
    /// Nothing is connected and nothing is being tried (also before the first message: the connection is made only
    /// when somebody asks for it, so no agent idles on the server for nobody).
    case idle
    case connecting(attempt: Int)
    case connected
    /// The connection is down while a message waits for it; the next try is in `retryIn` seconds.
    case reconnecting(attempt: Int, retryIn: Int, reason: ACPRemoteFailure)
    /// The connection ended and nobody asked for a new one: the next message connects again.
    case disconnected(ACPRemoteFailure)
    /// The server or the settings do not let the agent be used; it is not tried again until something changes.
    case refused(RemoteAgentIssue)

    /// `nil` for the end of the link (the panel keeps what it showed before).
    public init?(_ state: ACPRemoteState) {
        switch state {
        case .idle: self = .idle
        case .connecting(let attempt): self = .connecting(attempt: attempt)
        case .connected: self = .connected
        case .authenticationFailed(let reason): self = .refused(.authentication(reason))
        case .reconnecting(let attempt, let seconds, let reason):
            self = .reconnecting(attempt: attempt, retryIn: Int(max(seconds, 0).rounded(.up)), reason: reason)
        case .disconnected(let reason): self = .disconnected(reason)
        case .failed(let reason): self = .refused(RemoteAgentIssue(reason))
        case .ended: return nil
        }
    }

    /// Whether the panel has something to say about it.
    public var isNotable: Bool {
        switch self {
        case .idle, .connected: false
        case .connecting, .reconnecting, .disconnected, .refused: true
        }
    }
}

/// What the panel shows of the connection to its remote agent: it follows the states of the link of the running
/// conversation.
@MainActor
@Observable
public final class RemoteAgentConnection {
    public private(set) var status = RemoteAgentStatus.idle
    @ObservationIgnored private var follower: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    public init() {}

    /// Shows the states of this link from now on (the one that was followed before is dropped).
    func follow(_ link: ACPRemoteLink) {
        follower?.cancel()
        generation += 1
        let mine = generation
        status = .idle
        let states = link.states
        follower = Task { [weak self] in
            for await state in states {
                guard let self, mine == generation else { return }
                if let next = RemoteAgentStatus(state) { status = next }
            }
        }
    }

    /// Shows a reason that did not come from a link (the address of the settings is not valid).
    func show(_ issue: RemoteAgentIssue) {
        follower?.cancel()
        generation += 1
        status = .refused(issue)
    }

    /// Back to nothing: the conversation ended or another agent was chosen.
    func reset() {
        follower?.cancel()
        follower = nil
        generation += 1
        status = .idle
    }
}
