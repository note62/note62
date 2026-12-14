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

/// What is stored in the secret store for a remote agent: the token and the origin it was entered for. A token
/// is never sent to another origin than the one it belongs to (the address was edited, or the agent was replaced).
struct RemoteTokenRecord: Codable, Equatable {
    var origin: String
    var token: String
}

extension AgentSettingsModel {
    /// The scope the remote agents of `vault` live in: the settings of the vault when it has its own, otherwise the
    /// global ones. Agents of different scopes never share a token, not even a copy of an agent made when a vault
    /// got settings of its own.
    public func remoteScope(for vault: UUID?) -> String {
        vault.flatMap { usesOwnSettings($0) ? $0.uuidString.lowercased() : nil } ?? "global"
    }

    /// The account of the token of a remote agent in the secret store.
    public func remoteTokenAccount(agent: String, for vault: UUID? = nil) -> String {
        "acp-remote.\(remoteScope(for: vault)).\(agent).token"
    }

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

    /// Adds a remote agent with an ID of its own (a UUID, never reused, so no token can be inherited from an agent
    /// that was removed). An empty name becomes the host of the address.
    /// - Throws: `ACPRemoteAddressError` when the address or the name of the agent is not valid; nothing is added.
    ///   `CancellationError` when the scope of the vault changed meanwhile (the vault got settings of its own).
    @discardableResult
    public func addRemoteAgent(
        name: String, address: String, agentID: String? = nil, for vault: UUID? = nil
    ) async throws -> String {
        let endpoint = try ACPRemoteEndpoint(address: address, agentID: agentID)
        if let vault { ensureOwnSettings(for: vault) }
        let id = "remote-\(UUID().uuidString.lowercased())"
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = RemoteACPAgentSetting(
            id: id, name: trimmed.isEmpty ? (endpoint.url.host ?? id) : trimmed, address: endpoint.url.absoluteString,
            agentID: endpoint.agentID)
        // The scope and the account are fixed now (every operation here does so): the scope of the vault may change
        // while the Keychain answers, and the agent must not land in the other scope.
        let scope = remoteScope(for: vault)
        let account = remoteTokenAccount(agent: id, for: vault)
        // Belt and braces: nothing may be left in the store under this account.
        try? await secrets.removeSecret(for: account)
        guard remoteScope(for: vault) == scope else { throw CancellationError() }
        updateSettings(for: vault) { $0.remoteAgents.append(agent) }
        return id
    }

    /// Changes the name, the address and the agent of a remote agent. A token belongs to the origin (`scheme://host:port`)
    /// it was entered for: when the address moves to another origin the token is deleted and has to be entered again.
    /// - Throws: `ACPRemoteAddressError`; nothing is changed then.
    public func updateRemoteAgent(
        _ id: String, name: String, address: String, agentID: String?, for vault: UUID? = nil
    ) async throws {
        let endpoint = try ACPRemoteEndpoint(address: address, agentID: agentID)
        if let vault { ensureOwnSettings(for: vault) }
        guard let old = remoteAgent(id, for: vault) else { return }
        let account = remoteTokenAccount(agent: id, for: vault)
        guard let position = settings(for: vault).remoteAgents.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The address goes first and in one step: from then on a token of the old origin is not handed out and a
        // token saved now is bound to the new origin. Only then is a token of another origin deleted.
        updateSettings(for: vault) {
            $0.remoteAgents[position].name = trimmed.isEmpty ? (endpoint.url.host ?? id) : trimmed
            $0.remoteAgents[position].address = endpoint.url.absoluteString
            $0.remoteAgents[position].agentID = endpoint.agentID
        }
        if old.endpoint?.origin != endpoint.origin {
            await deleteRemoteToken(account: account, unlessBoundTo: endpoint.origin)
        }
    }

    /// Changes only the name.
    public func renameRemoteAgent(_ id: String, to name: String, for vault: UUID? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let position = settings(for: vault).remoteAgents.firstIndex(where: { $0.id == id })
        else { return }
        updateSettings(for: vault) { $0.remoteAgents[position].name = trimmed }
    }

    /// Removes the agent and its token. When the token cannot be deleted the agent stays (so that no token is left
    /// in the Keychain for nobody) and the error is shown (`remoteTokenError`); removing again tries again.
    public func removeRemoteAgent(_ id: String, for vault: UUID? = nil) async {
        if let vault { ensureOwnSettings(for: vault) }
        guard remoteAgent(id, for: vault) != nil else { return }
        // The scope is fixed now: the scope of the vault may change while the Keychain answers, and
        // the change must not land in the other scope (an agent with the same ID, a token left for nobody).
        let scope = remoteScope(for: vault)
        await deleteRemoteToken(account: remoteTokenAccount(agent: id, for: vault), unlessBoundTo: nil)
        guard remoteTokenError == nil, remoteScope(for: vault) == scope else { return }
        updateSettings(for: vault) {
            $0.remoteAgents.removeAll { $0.id == id }
            $0.disabledAgents.removeAll { $0 == AgentChoiceKey.remote(id) }
        }
    }

    /// Runs `body` when no other token operation runs (first come, first served).
    func withTokenLock<T>(_ body: () async -> T) async -> T {
        if tokenLockHeld {
            await withCheckedContinuation { tokenLockWaiters.append($0) }
        } else {
            tokenLockHeld = true
        }
        let result = await body()
        if tokenLockWaiters.isEmpty {
            tokenLockHeld = false
        } else {
            tokenLockWaiters.removeFirst().resume()
        }
        return result
    }

    /// Copies the tokens of the remote agents a vault still waits for (`AgentSettingsStore.pendingTokenCopies`) from the
    /// global scope to the scope of the vault. The global ones stay: other vaults may still be converted from them. A
    /// token the vault already has is kept. An agent is taken off the stored list only after its copy was made, so a
    /// failure (or the end of the app) leaves it for the next try (`resumeTokenCopies`).
    func copyRemoteTokens(to vault: UUID) {
        // One after another, and every token operation waits for the one before (`settleTokens`).
        let before = pendingTokenWork
        pendingTokenWork = Task { [weak self] in
            await before?.value
            await self?.withTokenLock { await self?.copyNow(to: vault) }
        }
    }

    /// Finishes the copying of tokens that an earlier run did not complete (the app was quit, the Keychain said no).
    public func resumeTokenCopies() {
        for vault in store.vaultsWithPendingTokenCopies() { copyRemoteTokens(to: vault) }
    }

    /// Waits until the copying of tokens to the scope of a vault is done.
    func settleTokens() async { await pendingTokenWork?.value }

    private func copyNow(to vault: UUID) async {
        let scope = vault.uuidString.lowercased()
        // An agent that was removed meanwhile has nothing to copy (and must not get a token it would never use).
        let existing = Set(override(for: vault)?.remoteAgents.map(\.id) ?? [])
        var remaining: [String] = []
        for id in store.pendingTokenCopies(for: vault) where existing.contains(id) {
            let target = "acp-remote.\(scope).\(id).token"
            do {
                let source = try await secrets.secret(for: "acp-remote.global.\(id).token")
                let present = try await secrets.secret(for: target) != nil
                if let source, !present {
                    try await secrets.setSecret(source, for: target)
                    remoteTokensStored.insert(target)
                }
            } catch {
                remoteTokenError = Self.describe(error)
                remaining.append(id)
            }
        }
        store.setPendingTokenCopies(remaining, for: vault)
    }

    // MARK: Token

    /// Stores the token of the agent together with the origin of its address. White space at the ends (a pasted
    /// newline) is dropped; a token that cannot be sent in a header (`ACPRemoteEndpoint.isValidToken`) is refused.
    /// The value is not kept. Returns whether it was stored.
    @discardableResult
    public func saveRemoteToken(_ token: String, agent id: String, for vault: UUID? = nil) async -> Bool {
        if let vault { ensureOwnSettings(for: vault) }
        // The account (the scope) is fixed before anything waits.
        let account = remoteTokenAccount(agent: id, for: vault)
        await settleTokens()
        return await withTokenLock { await storeRemoteToken(token, agent: id, for: vault, account: account) }
    }

    private func storeRemoteToken(_ token: String, agent id: String, for vault: UUID?, account: String) async -> Bool {
        // The origin is read once the lock is held: a change of the address that came first has been written.
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ACPRemoteEndpoint.isValidToken(trimmed), let origin = remoteAgent(id, for: vault)?.endpoint?.origin,
            remoteTokenAccount(agent: id, for: vault) == account
        else { return false }
        guard let data = try? JSONEncoder().encode(RemoteTokenRecord(origin: origin, token: trimmed)) else {
            return false
        }
        do {
            try await secrets.setSecret(String(bytes: data, encoding: .utf8) ?? "", for: account)
            remoteTokenError = nil
        } catch {
            remoteTokenError = Self.describe(error)
            return false
        }
        // The agent may have been removed (or the scope switched) while the token was being stored.
        guard remoteAgent(id, for: vault) != nil, remoteTokenAccount(agent: id, for: vault) == account else {
            try? await secrets.removeSecret(for: account)
            return false
        }
        remoteTokensStored.insert(account)
        return true
    }

    /// Deletes the token. A failure is shown in `remoteTokenError` and the token stays recorded as stored.
    public func removeRemoteToken(agent id: String, for vault: UUID? = nil) async {
        if let vault { ensureOwnSettings(for: vault) }
        await deleteRemoteToken(account: remoteTokenAccount(agent: id, for: vault), unlessBoundTo: nil)
    }

    /// Deletes the token, except one that was already entered for `origin` (saved while the address was changing).
    func deleteRemoteToken(account: String, unlessBoundTo origin: String?) async {
        await settleTokens()
        await withTokenLock {
            if let origin, await storedOrigin(of: account) == origin { return }
            do {
                try await secrets.removeSecret(for: account)
                remoteTokensStored.remove(account)
                remoteTokenError = nil
            } catch {
                remoteTokenError = Self.describe(error)
            }
        }
    }

    /// The origin a stored token was entered for, `nil` when there is none.
    private func storedOrigin(of account: String) async -> String? {
        guard let text = try? await secrets.secret(for: account) else { return nil }
        return (try? JSONDecoder().decode(RemoteTokenRecord.self, from: Data(text.utf8)))?.origin
    }

    public func hasRemoteToken(agent id: String, for vault: UUID? = nil) -> Bool {
        remoteTokensStored.contains(remoteTokenAccount(agent: id, for: vault))
    }

    /// Looks up which remote agents have a stored token (the values are dropped at once).
    public func refreshRemoteTokens(for vault: UUID? = nil) async {
        // The accounts are worked out first and the reading runs with the other token operations in line, so that a
        // token saved or deleted meanwhile is not overwritten by an older reading.
        var accounts: [String] = settings.remoteAgents.map { remoteTokenAccount(agent: $0.id, for: nil) }
        if let vault, usesOwnSettings(vault) {
            accounts += settings(for: vault).remoteAgents.map { remoteTokenAccount(agent: $0.id, for: vault) }
        }
        // Only the newest reading counts: when the vault (the scope) changes while an older one is still waiting for
        // the Keychain, the older result is dropped, so it cannot show the tokens of the scope that was left.
        remoteRefreshGeneration += 1
        let mine = remoteRefreshGeneration
        if let vault, !store.pendingTokenCopies(for: vault).isEmpty { copyRemoteTokens(to: vault) }
        await settleTokens()
        await withTokenLock {
            guard mine == remoteRefreshGeneration else { return }
            var stored = Set<String>()
            for account in accounts where (try? await secrets.secret(for: account)) != nil { stored.insert(account) }
            guard mine == remoteRefreshGeneration else { return }
            remoteTokensStored = stored
        }
    }

    /// Reads the token for a connection to `endpoint`. The link asks for it before every try and does not keep it.
    /// A token entered for another origin is not handed out: the answer is `nil` (the link reports "no token").
    func remoteTokenProvider(
        agent id: String, for vault: UUID?, endpoint: ACPRemoteEndpoint
    ) -> @Sendable () async throws -> String? {
        let secrets = secrets
        let account = remoteTokenAccount(agent: id, for: vault)
        let origin = endpoint.origin
        return { [weak self] in
            // A copy of the tokens made for a vault that was just converted may still be running.
            await self?.settleTokens()
            guard let text = try await secrets.secret(for: account),
                let record = try? JSONDecoder().decode(RemoteTokenRecord.self, from: Data(text.utf8)),
                record.origin == origin
            else { return nil }
            return record.token
        }
    }

    /// What the server is told about the agent: the access and the excluded folders of the settings that apply to the
    /// vault, at the moment of the call (the link asks again at every connection). The server enforces neither as a
    /// limit: with full access it answers the requests of the agent itself, with ask it passes them on, and the folders
    /// are left out of what it gives the agent as context (docs/08, "Vzdálení agenti").
    public func remotePolicy(for vault: UUID? = nil) -> ACPRemotePolicy {
        let current = settings(for: vault)
        return ACPRemotePolicy(
            access: ACPRemoteAccess(rawValue: current.permission.rawValue) ?? .ask,
            excludedFolders: current.excludedFolders)
    }

    /// The link to a remote agent of the settings, for the panel (`open()` gives the transport of an `ACPClient`
    /// with `ACPClientConfiguration.isRemote`). `nil` when the agent does not exist or its address is not valid.
    public func remoteLink(
        for id: String, vault: UUID? = nil, connector: any ACPRemoteSocketConnector = RemoteAgentNetwork.connector,
        options: ACPRemoteOptions = ACPRemoteOptions()
    ) -> ACPRemoteLink? {
        guard let endpoint = remoteAgent(id, for: vault)?.endpoint else { return nil }
        // Asked for at every connection, so that a new connection after a drop carries the rules of now.
        return ACPRemoteLink(
            endpoint: endpoint, token: remoteTokenProvider(agent: id, for: vault, endpoint: endpoint),
            policy: { [weak self] in await self?.remotePolicy(for: vault) ?? ACPRemotePolicy() }, connector: connector,
            options: options)
    }
}

/// The network of the remote agents of the app.
public enum RemoteAgentNetwork {
    /// The WebSocket of the system. Redirects are not followed, so the token never goes to another host.
    public static var connector: any ACPRemoteSocketConnector { URLSessionACPRemoteSocketConnector() }
}
