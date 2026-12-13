import AgentKit
import Foundation
import Observation

/// What the test of the connection to a remote agent found out (the button "Test connection" in the settings).
public enum RemoteAgentTestOutcome: Sendable, Equatable {
    /// The server let the client in and the agent answered. No prompt was sent, so no model was asked anything.
    case ready(agentName: String?, agentVersion: String?)
    case invalidAddress(ACPRemoteAddressError)
    case authenticationFailed(ACPRemoteAuthFailure)
    case unreachable(ACPRemoteFailure)
    case incompatible
    case agentFailed
}

/// The state of the test of one agent.
public enum RemoteAgentTestState: Sendable, Equatable {
    case idle
    case testing
    case finished(RemoteAgentTestOutcome)
}

/// Tests the connection to a remote agent of the settings: connects once (no retries), lets the server start the
/// agent, asks it `initialize` and closes. It works in the sandboxed build (the network is all it needs).
@MainActor
@Observable
public final class RemoteAgentTester {
    public private(set) var states: [String: RemoteAgentTestState] = [:]
    @ObservationIgnored private let settings: AgentSettingsModel
    @ObservationIgnored private let connector: any ACPRemoteSocketConnector
    @ObservationIgnored private let options: ACPRemoteOptions
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async -> Void

    public init(
        settings: AgentSettingsModel, connector: any ACPRemoteSocketConnector = RemoteAgentNetwork.connector,
        options: ACPRemoteOptions = ACPRemoteOptions(),
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.settings = settings
        self.connector = connector
        self.options = options
        self.sleep = sleep
    }

    public func state(of agent: String) -> RemoteAgentTestState { states[agent] ?? .idle }

    /// Runs the test. A second call for an agent that is being tested does nothing.
    public func test(agent id: String, vault: UUID? = nil) async {
        guard state(of: id) != .testing, let agent = settings.remoteAgent(id, for: vault) else { return }
        states[id] = .testing
        // Everything that depends on the scope is read now: the vault may switch between Default and Custom while
        // the test runs, and then its result belongs to nobody.
        let scope = settings.remoteScope(for: vault)
        let policy = settings.remotePolicy(for: vault)
        let endpoint: ACPRemoteEndpoint
        do {
            endpoint = try ACPRemoteEndpoint(address: agent.address, agentID: agent.agentID)
        } catch {
            states[id] = .finished(.invalidAddress((error as? ACPRemoteAddressError) ?? .malformed))
            return
        }
        let provider = settings.remoteTokenProvider(agent: id, for: vault, endpoint: endpoint)
        let token = try? await provider()
        let result = await ACPRemoteProbe.run(
            endpoint: endpoint, token: token, policy: policy, connector: connector, options: options, sleep: sleep)
        states[id] = settings.remoteScope(for: vault) == scope ? .finished(Self.outcome(result)) : .idle
    }

    nonisolated static func outcome(_ result: ACPRemoteProbeResult) -> RemoteAgentTestOutcome {
        switch result {
        case .ready(let name, let version): .ready(agentName: name, agentVersion: version)
        case .authenticationFailed(let reason): .authenticationFailed(reason)
        case .unreachable(let reason): .unreachable(reason)
        case .incompatible: .incompatible
        case .agentFailed: .agentFailed
        }
    }
}
