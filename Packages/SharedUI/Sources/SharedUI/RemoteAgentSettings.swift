import AgentKit
import Foundation

/// A remote ACP agent of the settings (docs/08, "Vzdálení agenti"): an agent that runs on a server over a copy of the
/// vault there, reached over a WebSocket. The token is not here: it lives in the `SecretStore` (the Keychain) and
/// never in the defaults or a log. It works in the sandboxed build too: it needs the network, not a process.
public struct RemoteACPAgentSetting: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// The address of the WebSocket as `ACPRemoteEndpoint` normalized it (`wss://…`, `ws://` only to this computer).
    public var address: String
    /// The agent the server should start (`X-Note62-Agent`); `nil` is the default one of the server.
    public var agentID: String?

    public init(id: String, name: String, address: String, agentID: String? = nil) {
        self.id = id
        self.name = name
        self.address = address
        self.agentID = agentID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? id
        address = (try? container.decodeIfPresent(String.self, forKey: .address)) ?? ""
        agentID = try? container.decodeIfPresent(String.self, forKey: .agentID)
    }

    /// The endpoint, `nil` when the stored address is not valid (a hand-edited file).
    public var endpoint: ACPRemoteEndpoint? { try? ACPRemoteEndpoint(address: address, agentID: agentID) }
}

extension AgentChoiceKey {
    /// A remote ACP agent of the settings.
    public static func remote(_ id: String) -> String { "remote:\(id)" }
}

extension AgentSettingsModel {
    /// The account of the token of a remote agent in the secret store.
    public func remoteTokenAccount(agent: String) -> String { "acp-remote.\(agent).token" }

    public func remoteAgent(_ id: String, for vault: UUID? = nil) -> RemoteACPAgentSetting? {
        settings(for: vault).remoteAgents.first { $0.id == id }
    }

    /// Checks an address (and the name of the agent) the way it will be used: the same rules as the connection. Only
    /// `wss://` goes to other computers, `ws://` only to this one.
    public static func validateRemoteAddress(
        _ text: String, agentID: String? = nil
    ) -> Result<ACPRemoteEndpoint, ACPRemoteAddressError> {
        Result { try ACPRemoteEndpoint(address: text, agentID: agentID) }.mapError {
            ($0 as? ACPRemoteAddressError) ?? .malformed
        }
    }

    private func takenRemoteIDs() -> [String] {
        var ids = settings.remoteAgents.map(\.id)
        for other in store.overrideVaults() { ids += override(for: other)?.remoteAgents.map(\.id) ?? [] }
        return ids
    }

    /// Adds a remote agent. The tokens are kept under the ID of the agent, so agents made on their own in different
    /// scopes get different IDs. An empty name becomes the host of the address.
    /// - Throws: `ACPRemoteAddressError` when the address or the name of the agent is not valid; nothing is added.
    @discardableResult
    public func addRemoteAgent(
        name: String, address: String, agentID: String? = nil, for vault: UUID? = nil
    ) throws -> String {
        let endpoint = try ACPRemoteEndpoint(address: address, agentID: agentID)
        let taken = Set(takenRemoteIDs() + settings(for: vault).remoteAgents.map(\.id))
        var id = "remote"
        var number = 2
        while taken.contains(id) {
            id = "remote-\(number)"
            number += 1
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = RemoteACPAgentSetting(
            id: id, name: trimmed.isEmpty ? (endpoint.url.host ?? id) : trimmed, address: endpoint.url.absoluteString,
            agentID: endpoint.agentID)
        updateSettings(for: vault) { $0.remoteAgents.append(agent) }
        return id
    }

    /// Changes the name, the address and the agent of a remote agent. The token stays.
    /// - Throws: `ACPRemoteAddressError`; nothing is changed then.
    public func updateRemoteAgent(
        _ id: String, name: String, address: String, agentID: String?, for vault: UUID? = nil
    ) throws {
        let endpoint = try ACPRemoteEndpoint(address: address, agentID: agentID)
        guard let position = settings(for: vault).remoteAgents.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updateSettings(for: vault) {
            $0.remoteAgents[position].name = trimmed.isEmpty ? (endpoint.url.host ?? id) : trimmed
            $0.remoteAgents[position].address = endpoint.url.absoluteString
            $0.remoteAgents[position].agentID = endpoint.agentID
        }
    }

    /// Whether another scope than `vault` has a remote agent with this ID (the token is shared by those copies).
    private func isRemoteTokenUsedElsewhere(agent id: String, besides vault: UUID?) -> Bool {
        func uses(_ settings: AgentSettings) -> Bool { settings.remoteAgents.contains { $0.id == id } }
        let ownScope = vault.flatMap { usesOwnSettings($0) ? $0 : nil }
        if ownScope != nil, uses(settings) { return true }
        return store.overrideVaults().contains { other in other != ownScope && override(for: other).map(uses) == true }
    }

    /// Removes the agent. Its token goes with it, unless another scope still has an agent with this ID.
    public func removeRemoteAgent(_ id: String, for vault: UUID? = nil) async {
        guard remoteAgent(id, for: vault) != nil else { return }
        if !isRemoteTokenUsedElsewhere(agent: id, besides: vault) {
            let account = remoteTokenAccount(agent: id)
            try? await secrets.removeSecret(for: account)
            remoteTokensStored.remove(account)
        }
        updateSettings(for: vault) {
            $0.remoteAgents.removeAll { $0.id == id }
            $0.disabledAgents.removeAll { $0 == AgentChoiceKey.remote(id) }
        }
    }

    // MARK: Token

    /// Stores the token of the agent. White space at the ends (a pasted newline) is dropped; a token that cannot be
    /// sent in a header (`ACPRemoteEndpoint.isValidToken`) is refused. The value is not kept. Returns whether it was
    /// stored.
    @discardableResult
    public func saveRemoteToken(_ token: String, agent id: String, for vault: UUID? = nil) async -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ACPRemoteEndpoint.isValidToken(trimmed), remoteAgent(id, for: vault) != nil else { return false }
        let account = remoteTokenAccount(agent: id)
        do {
            try await secrets.setSecret(trimmed, for: account)
        } catch {
            keyState = .unavailable(Self.describe(error))
            return false
        }
        // The agent may have been removed while the token was being stored.
        guard remoteAgent(id, for: vault) != nil else {
            try? await secrets.removeSecret(for: account)
            return false
        }
        remoteTokensStored.insert(account)
        return true
    }

    public func removeRemoteToken(agent id: String, for vault: UUID? = nil) async {
        let account = remoteTokenAccount(agent: id)
        if !isRemoteTokenUsedElsewhere(agent: id, besides: vault) {
            try? await secrets.removeSecret(for: account)
            remoteTokensStored.remove(account)
        }
    }

    public func hasRemoteToken(agent id: String) -> Bool {
        remoteTokensStored.contains(remoteTokenAccount(agent: id))
    }

    /// Looks up which remote agents have a stored token (the values are dropped at once).
    public func refreshRemoteTokens(for vault: UUID? = nil) async {
        var agents = settings.remoteAgents
        if let vault, let own = override(for: vault) { agents += own.remoteAgents }
        var stored = Set<String>()
        for agent in agents {
            let account = remoteTokenAccount(agent: agent.id)
            if (try? await secrets.secret(for: account)) != nil { stored.insert(account) }
        }
        remoteTokensStored = stored
    }

    /// Reads the token for a connection. The link asks for it before every try and does not keep it.
    func remoteTokenProvider(agent id: String) -> @Sendable () async throws -> String? {
        let secrets = secrets
        let account = remoteTokenAccount(agent: id)
        return { try await secrets.secret(for: account) }
    }

    /// The link to a remote agent of the settings, for the panel (`open()` gives the transport of an `ACPClient`
    /// with `ACPClientConfiguration.isRemote`). `nil` when the agent does not exist or its address is not valid.
    public func remoteLink(
        for id: String, vault: UUID? = nil, connector: any ACPRemoteSocketConnector = RemoteAgentNetwork.connector,
        options: ACPRemoteOptions = ACPRemoteOptions()
    ) -> ACPRemoteLink? {
        guard let endpoint = remoteAgent(id, for: vault)?.endpoint else { return nil }
        return ACPRemoteLink(
            endpoint: endpoint, token: remoteTokenProvider(agent: id), connector: connector, options: options)
    }
}

/// The network of the remote agents of the app.
public enum RemoteAgentNetwork {
    /// The WebSocket of the system. Redirects are not followed, so the token never goes to another host.
    public static var connector: any ACPRemoteSocketConnector { URLSessionACPRemoteSocketConnector() }
}
