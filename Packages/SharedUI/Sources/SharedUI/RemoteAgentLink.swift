import AgentKit
import Foundation

/// What the panel needs to open the link to a remote agent: the socket, the timing and the pauses. The tests of the
/// panel pass a fake socket and pauses they drive themselves, so no real network and no real time are involved.
public struct RemoteLinkEnvironment: Sendable {
    public var connector: any ACPRemoteSocketConnector
    public var options: ACPRemoteOptions
    public var sleep: @Sendable (TimeInterval) async -> Void

    public init(
        connector: any ACPRemoteSocketConnector, options: ACPRemoteOptions = ACPRemoteOptions(),
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.connector = connector
        self.options = options
        self.sleep = sleep
    }

    /// The WebSocket of the system.
    public static var live: RemoteLinkEnvironment { RemoteLinkEnvironment(connector: RemoteAgentNetwork.connector) }
}

/// Remembers the rules the server was told at the last connection (the permission level and the excluded folders): the
/// panel ends the conversation when the settings differ from them, because a running connection does not learn
/// about a change (docs/08, "Změna pravidel za běhu").
final class RemotePolicyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ACPRemotePolicy?

    var policy: ACPRemotePolicy? { lock.withLock { value } }
    func record(_ policy: ACPRemotePolicy) { lock.withLock { value = policy } }
}

extension AgentSettingsModel {
    /// A link to the remote agent for the conversation of the panel. The token and the rules are read again for every
    /// try, so a connection after a drop carries what is set now; the rules the server got are noted in `recorder`.
    func panelRemoteLink(
        agent id: String, vault: UUID?, endpoint: ACPRemoteEndpoint, recorder: RemotePolicyRecorder
    ) -> ACPRemoteLink {
        let network = remoteEnvironment
        return ACPRemoteLink(
            endpoint: endpoint, token: remoteTokenProvider(agent: id, for: vault, endpoint: endpoint),
            policy: { [weak self] in
                let policy = await self?.remotePolicy(for: vault) ?? ACPRemotePolicy()
                recorder.record(policy)
                return policy
            }, connector: network.connector, options: network.options, sleep: network.sleep)
    }
}
