import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

/// The settings of the agent belong to a vault (docs/09): the vaults that exist get a copy of what was shared before,
/// a new vault starts empty, and nothing is lost on the way.
@MainActor
@Suite struct AgentSettingsMigrationTests {
    private let vaultA = UUID()
    private let vaultB = UUID()
    private let address = "wss://agents.example.com/acp"

    /// A device with the shared settings of the earlier version: an ACP agent with a secret, a remote agent with a
    /// token, the permission level, an excluded folder and a chosen model.
    private struct Device {
        let model: AgentSettingsModel
        let secrets: InMemorySecretStore
        let store: MemoryAgentSettingsStore
        let acpAgent: String
        let remoteAgent: String
    }

    private func legacyDevice() async throws -> Device {
        let secrets = InMemorySecretStore()
        let store = MemoryAgentSettingsStore()
        let model = AgentSettingsModel(store: store, secrets: secrets)
        let acp = model.addACPAgent(preset: ACPAgentCommand.presets[0])
        model.setDefaultAgent(acp)
        #expect(await model.saveACPSecret(agent: acp, variable: "KEY", value: "acp-secret"))
        let remote = try await model.addRemoteAgent(name: "Home", address: address)
        #expect(await model.saveRemoteToken("remote-token", agent: remote))
        model.setHistoryRetention(days: 30)
        model.addExcludedFolder("Personal")
        model.setModel("claude-opus-5-5")
        model.setAgent(AgentChoiceKey.acp(acp), enabled: false)
        return Device(model: model, secrets: secrets, store: store, acpAgent: acp, remoteAgent: remote)
    }

    @Test func everyKnownVaultGetsACopyOfTheSharedSettings() async throws {
        let device = try await legacyDevice()
        let model = device.model
        let shared = model.settings
        model.migrateLegacySettings(vaults: [vaultA, vaultB])

        for vault in [vaultA, vaultB] {
            #expect(model.usesOwnSettings(vault))
            #expect(model.settings(for: vault) == shared)
            #expect(model.settings(for: vault).acpAgents.map(\.id) == [device.acpAgent])
            #expect(model.settings(for: vault).remoteAgents.map(\.id) == [device.remoteAgent])
            #expect(model.settings(for: vault).defaultAgentID == device.acpAgent)
            #expect(model.settings(for: vault).historyRetentionDays == 30)
            #expect(model.settings(for: vault).excludedFolders == ["Personal"])
            #expect(model.settings(for: vault).model == "claude-opus-5-5")
            #expect(!model.settings(for: vault).isAgentEnabled(AgentChoiceKey.acp(device.acpAgent)))
        }
    }

    @Test func theSecretsAndTheTokensStayAvailableInEveryConvertedVault() async throws {
        let device = try await legacyDevice()
        let model = device.model
        model.migrateLegacySettings(vaults: [vaultA, vaultB])
        await model.settleTokens()

        // The secret of the ACP agent lives under the ID of the agent, so every copy still reaches it.
        let account = model.secretAccount(agent: device.acpAgent, variable: "KEY")
        #expect(await device.secrets.secret(for: account) == "acp-secret")
        #expect(model.settings(for: vaultA).acpAgents.first?.secretVariables == ["KEY"])
        // The remote token was copied to the scope of each vault, and the link of the vault reads it.
        for vault in [vaultA, vaultB] {
            let copied = "acp-remote.\(vault.uuidString.lowercased()).\(device.remoteAgent).token"
            let record = try #require(await device.secrets.secret(for: copied))
            #expect(record.contains("remote-token"))
            #expect(model.remoteTokenAccount(agent: device.remoteAgent, for: vault) == copied)
            #expect(model.hasRemoteToken(agent: device.remoteAgent, for: vault))
        }
        // What a connection of the vault would send is the token that was entered before.
        let endpoint = try #require(model.remoteAgent(device.remoteAgent, for: vaultA)?.endpoint)
        let provider = model.remoteTokenProvider(agent: device.remoteAgent, for: vaultA, endpoint: endpoint)
        #expect(try await provider() == "remote-token")
    }

    @Test func aChangeInOneVaultNeverReachesAnotherOrTheSharedSettings() async throws {
        let device = try await legacyDevice()
        let model = device.model
        let shared = model.settings
        model.migrateLegacySettings(vaults: [vaultA, vaultB])

        model.setHistoryRetention(days: 7, for: vaultA)
        model.updateSettings(for: vaultA) { $0.excludedFolders = [] }
        await model.removeACPAgent(device.acpAgent, for: vaultA)
        await model.removeRemoteAgent(device.remoteAgent, for: vaultA)

        #expect(model.settings(for: vaultA).historyRetentionDays == 7)
        #expect(model.settings(for: vaultA).acpAgents.isEmpty)
        #expect(model.settings(for: vaultA).remoteAgents.isEmpty)
        #expect(model.settings(for: vaultB) == shared)
        #expect(model.settings == shared)
        // The other vault keeps the secret and the token the first one gave up.
        let account = model.secretAccount(agent: device.acpAgent, variable: "KEY")
        #expect(await device.secrets.secret(for: account) == "acp-secret")
        let copied = "acp-remote.\(vaultB.uuidString.lowercased()).\(device.remoteAgent).token"
        #expect(await device.secrets.secret(for: copied) != nil)
        let gone = "acp-remote.\(vaultA.uuidString.lowercased()).\(device.remoteAgent).token"
        #expect(await device.secrets.secret(for: gone) == nil)
    }

    @Test func theSecretOfAnAgentGoesWhenTheLastVaultDropsIt() async throws {
        let device = try await legacyDevice()
        let model = device.model
        model.migrateLegacySettings(vaults: [vaultA, vaultB])
        let account = model.secretAccount(agent: device.acpAgent, variable: "KEY")

        await model.removeACPAgent(device.acpAgent, for: vaultA)
        #expect(await device.secrets.secret(for: account) != nil)
        // The shared settings are only the source of the copies: they do not keep the secret alive.
        await model.removeACPAgent(device.acpAgent, for: vaultB)
        #expect(await device.secrets.secret(for: account) == nil)
    }

    @Test func aVaultThatAppearsLaterStartsWithNoAgent() async throws {
        let device = try await legacyDevice()
        let model = device.model
        model.migrateLegacySettings(vaults: [vaultA])
        let fresh = UUID()

        let start = model.settings(for: fresh)
        #expect(start.acpAgents.isEmpty)
        #expect(start.remoteAgents.isEmpty)
        #expect(start.defaultAgentID == nil)
        #expect(start.excludedFolders.isEmpty)
        #expect(start.historyRetentionDays == AgentSettings.defaultRetentionDays)
        #expect(start.model == ClaudeConfiguration.defaultModel)
        // Every provider and the model of the device are off in the panel.
        for choice in ProviderChoice.allCases {
            let key = choice == .appleOnDevice ? AgentChoiceKey.device : AgentChoiceKey.api(choice)
            #expect(!start.isAgentEnabled(key))
        }
        // The first change gives the vault its settings, on top of the empty start and not of the shared ones.
        model.setHistoryRetention(days: 7, for: fresh)
        #expect(model.usesOwnSettings(fresh))
        #expect(model.settings(for: fresh).acpAgents.isEmpty)
        #expect(model.settings(for: fresh).historyRetentionDays == 7)
        #expect(model.settings(for: vaultA).acpAgents.map(\.id) == [device.acpAgent])
    }

    @Test func aVaultThatAlreadyHadItsOwnSettingsKeepsThem() async throws {
        let device = try await legacyDevice()
        let model = device.model
        model.ensureOwnSettings(for: vaultA)
        model.setHistoryRetention(days: 7, for: vaultA)
        model.migrateLegacySettings(vaults: [vaultA, vaultB])
        #expect(model.settings(for: vaultA).historyRetentionDays == 7)
        #expect(model.settings(for: vaultB).historyRetentionDays == 30)
    }

    @Test func theConversionRunsOnceAndSurvivesARestart() async throws {
        let suite = "note62.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsAgentSettingsStore(defaults: defaults)
        let first = AgentSettingsModel(store: store, secrets: InMemorySecretStore())
        first.setHistoryRetention(days: 30)
        first.migrateLegacySettings(vaults: [vaultA])

        let second = AgentSettingsModel(
            store: UserDefaultsAgentSettingsStore(defaults: defaults), secrets: InMemorySecretStore())
        #expect(second.legacyMigrated)
        #expect(second.settings(for: vaultA).historyRetentionDays == 30)
        // A later call does not give a vault the shared settings.
        second.migrateLegacySettings(vaults: [vaultB])
        #expect(!second.usesOwnSettings(vaultB))
        #expect(second.settings(for: vaultB).acpAgents.isEmpty)
        #expect(second.settings(for: vaultB).historyRetentionDays == AgentSettings.defaultRetentionDays)
    }

    @Test func aCopyOfTokensThatFailedIsStoredAndFinishedLater() async throws {
        let secrets = RefusingWriteStore()
        let store = MemoryAgentSettingsStore()
        let model = AgentSettingsModel(store: store, secrets: secrets)
        let remote = try await model.addRemoteAgent(name: "Home", address: address)
        #expect(await model.saveRemoteToken("remote-token", agent: remote))
        await secrets.refuseWrites(true)

        model.migrateLegacySettings(vaults: [vaultA])
        await model.settleTokens()
        // The conversion is done, but the copy is not: the work is still stored and the error is shown.
        #expect(model.legacyMigrated)
        #expect(store.pendingTokenCopies(for: vaultA) == [remote])
        #expect(model.remoteTokenError != nil)
        #expect(!model.hasRemoteToken(agent: remote, for: vaultA))

        // After a restart (a new model over the same stores) the copy is finished and the stored work is gone.
        await secrets.refuseWrites(false)
        let restarted = AgentSettingsModel(store: store, secrets: secrets)
        restarted.resumeTokenCopies()
        await restarted.settleTokens()
        #expect(store.pendingTokenCopies(for: vaultA).isEmpty)
        #expect(store.vaultsWithPendingTokenCopies().isEmpty)
        #expect(restarted.hasRemoteToken(agent: remote, for: vaultA))
        let copied = "acp-remote.\(vaultA.uuidString.lowercased()).\(remote).token"
        #expect(await secrets.secret(for: copied)?.contains("remote-token") == true)
    }

    @Test func anAgentRemovedBeforeTheCopyIsFinishedGetsNoToken() async throws {
        let secrets = RefusingWriteStore()
        let store = MemoryAgentSettingsStore()
        let model = AgentSettingsModel(store: store, secrets: secrets)
        let remote = try await model.addRemoteAgent(name: "Home", address: address)
        #expect(await model.saveRemoteToken("remote-token", agent: remote))
        await secrets.refuseWrites(true)
        model.migrateLegacySettings(vaults: [vaultA])
        await model.settleTokens()
        await secrets.refuseWrites(false)

        await model.removeRemoteAgent(remote, for: vaultA)
        model.resumeTokenCopies()
        await model.settleTokens()
        #expect(store.pendingTokenCopies(for: vaultA).isEmpty)
        let copied = "acp-remote.\(vaultA.uuidString.lowercased()).\(remote).token"
        #expect(await secrets.secret(for: copied) == nil)
    }
}

/// A secret store whose writes can be refused, as a Keychain that says no.
private actor RefusingWriteStore: SecretStore {
    private struct Refused: Error {}
    private var values: [String: String] = [:]
    private var refusing = false

    func refuseWrites(_ refuse: Bool) { refusing = refuse }
    func secret(for account: String) async -> String? { values[account] }
    func setSecret(_ value: String, for account: String) async throws {
        if refusing { throw Refused() }
        values[account] = value
    }
    func removeSecret(for account: String) async throws { values[account] = nil }
}
