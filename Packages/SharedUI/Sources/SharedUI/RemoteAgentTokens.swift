import AgentKit
import Foundation

/// The tokens of the remote agents of a vault that has agent settings of its own: they live in the secret store
/// (the Keychain) under the vault ID (`acp-remote.<vault ID>.<agent>.token`, ``AgentSettingsModel``), so the
/// adoption of the shared vault ID (#1008) moves them like the secrets of the synchronization. A vault that uses the
/// global settings keeps its agents' tokens in the `global` scope: nothing to move.
public struct RemoteAgentTokens: Sendable {
    public var store: any AgentSettingsStore
    public var secrets: any SecretStore

    public init(store: any AgentSettingsStore, secrets: any SecretStore) {
        self.store = store
        self.secrets = secrets
    }

    /// The settings in `UserDefaults` and the tokens in the Keychain, as the app keeps them.
    public static var live: RemoteAgentTokens {
        RemoteAgentTokens(store: UserDefaultsAgentSettingsStore(), secrets: KeychainSecretStore())
    }

    static func account(_ vault: UUID, agent: String) -> String {
        AgentSettingsModel.remoteTokenAccount(scope: vault.uuidString.lowercased(), agent: agent)
    }

    /// The remote agents in the settings of `vault` (none when it uses the global ones).
    func agents(of vault: UUID) -> [String] {
        store.loadOverride(for: vault)?.remoteAgents.map(\.id) ?? []
    }

    /// Copies the tokens of `from` to `to`, before the journal of the adoption is written (the settings still have
    /// the old ID then). A token `to` already has stays.
    func copy(from: UUID, to: UUID) async throws {
        for agent in agents(of: from) {
            guard let token = try await secrets.secret(for: Self.account(from, agent: agent)),
                try await secrets.secret(for: Self.account(to, agent: agent)) == nil
            else { continue }
            try await secrets.setSecret(token, for: Self.account(to, agent: agent))
        }
    }

    /// Removes the tokens of `from` once the adoption ended (the settings may have the new ID by then).
    func remove(of from: UUID, adoptedAs to: UUID) async {
        for agent in Set(agents(of: from) + agents(of: to)) {
            try? await secrets.removeSecret(for: Self.account(from, agent: agent))
        }
    }
}
