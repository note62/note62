import AgentKit
import Foundation

extension ACPRemoteOptions {
    /// The standard options with the language the app runs in.
    public static var ofApp: ACPRemoteOptions {
        var options = ACPRemoteOptions()
        options.language = .ofApp
        return options
    }
}

/// What the panel needs to open the link to a remote agent: the socket, the timing and the pauses. The tests of the
/// panel pass a fake socket and pauses they drive themselves, so no real network and no real time are involved.
public struct RemoteLinkEnvironment: Sendable {
    public var connector: any ACPRemoteSocketConnector
    public var options: ACPRemoteOptions
    public var sleep: @Sendable (TimeInterval) async -> Void

    public init(
        connector: any ACPRemoteSocketConnector, options: ACPRemoteOptions = .ofApp,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.connector = connector
        self.options = options
        self.sleep = sleep
    }

    /// The WebSocket of the system.
    public static var live: RemoteLinkEnvironment { RemoteLinkEnvironment(connector: RemoteAgentNetwork.connector) }
}

extension AgentSettingsModel {
    /// A link to the remote agent for the conversation of the panel. The token is read again for every
    /// try, so a connection after a drop carries what is set now.
    func panelRemoteLink(
        agent id: String, vault: UUID?, endpoint: ACPRemoteEndpoint
    ) -> ACPRemoteLink {
        let network = remoteEnvironment
        return ACPRemoteLink(
            endpoint: endpoint, token: remoteTokenProvider(agent: id, for: vault, endpoint: endpoint),
            connector: sealed(network.connector, vault: vault, endpoint: endpoint), options: network.options,
            sleep: network.sleep)
    }

    /// The connector for one agent of one vault: it seals the messages where they have to be.
    func sealed(
        _ connector: any ACPRemoteSocketConnector, vault: UUID?, endpoint: ACPRemoteEndpoint
    ) -> any ACPRemoteSocketConnector {
        let provider = remoteSecurity
        return SealedRemoteSocketConnector(base: connector) { await provider(vault, endpoint) }
    }
}
