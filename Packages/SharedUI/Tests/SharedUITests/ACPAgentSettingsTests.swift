import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

@MainActor
@Suite struct ACPAgentSettingsTests {
    private func model(
        _ store: MemoryAgentSettingsStore = MemoryAgentSettingsStore(),
        secrets: InMemorySecretStore = InMemorySecretStore()
    ) -> AgentSettingsModel {
        AgentSettingsModel(store: store, secrets: secrets)
    }

    @Test func startsWithoutAgentsAndWithTheAPI() {
        let model = model()
        #expect(model.settings.acpAgents.isEmpty)
        #expect(model.settings.legacyDefaultAgentID == nil)
    }

    @Test func presetsBecomeAgentsWithoutAnyPath() throws {
        let model = model()
        for preset in ACPAgentCommand.presets { model.addACPAgent(preset: preset) }
        #expect(model.settings.acpAgents.map(\.id) == ACPAgentCommand.presets.map(\.id))
        // The command is a name for the PATH of the login shell, never a path of this machine.
        #expect(model.settings.acpAgents.allSatisfy { !$0.executable.contains("/") })
        #expect(model.acpAgent("claude-code")?.executable == "claude-agent-acp")
    }

    @Test func aPresetAddedTwiceGetsAnotherID() {
        let model = model()
        let preset = ACPAgentCommand.presets[0]
        let first = model.addACPAgent(preset: preset)
        let second = model.addACPAgent(preset: preset)
        #expect(first != second)
        #expect(model.settings.acpAgents.count == 2)
    }

    @Test func anAgentCanBeEditedAndKeepsItsID() throws {
        let model = model()
        let id = model.addACPAgent(named: "Mine")
        var agent = try #require(model.acpAgent(id))
        agent.name = "  Custom  "
        agent.executable = " my-agent "
        agent.arguments = ["--acp", "--flag value"]
        agent.environment = ["MODE": "fast", "not valid": "x"]
        model.updateACPAgent(agent)
        let saved = try #require(model.acpAgent(id))
        #expect(saved.name == "Custom")
        #expect(saved.executable == "my-agent")
        #expect(saved.arguments == ["--acp", "--flag value"])
        #expect(saved.environment == ["MODE": "fast"])
    }

    @Test func aStaleEditorCannotWriteASecretVariableBackToThePlainSettings() async throws {
        let model = model()
        let id = model.addACPAgent(named: "Mine")
        var stale = try #require(model.acpAgent(id))
        stale.environment = ["FAKE_API_KEY": "plain-value", "MODE": "fast"]
        model.updateACPAgent(stale)
        #expect(await model.saveACPSecret(agent: id, variable: "FAKE_API_KEY", value: "top-secret-value"))
        // The editor still holds the old environment and saves it after another edit.
        stale.name = "Renamed"
        model.updateACPAgent(stale)
        let saved = try #require(model.acpAgent(id))
        #expect(saved.name == "Renamed")
        #expect(saved.environment == ["MODE": "fast"])
        #expect(saved.secretVariables == ["FAKE_API_KEY"])
    }

    @Test func aSecretVariableIsDroppedFromThePlainEnvironmentOfEveryCopyOfTheAgent() async throws {
        let model = model()
        let vault = UUID()
        let id = model.addACPAgent(named: "Mine")
        var agent = try #require(model.acpAgent(id))
        agent.environment = ["FAKE_API_KEY": "plain-global", "MODE": "fast"]
        model.updateACPAgent(agent)
        model.ensureOwnSettings(for: vault)
        var own = try #require(model.acpAgent(id, for: vault))
        own.environment = ["FAKE_API_KEY": "plain-own", "MODE": "slow"]
        model.updateACPAgent(own, for: vault)
        // The secret is saved in the scope of the vault; the global copy has to lose the plain value too.
        #expect(await model.saveACPSecret(agent: id, variable: "FAKE_API_KEY", value: "top-secret", for: vault))
        #expect(model.acpAgent(id)?.environment == ["MODE": "fast"])
        #expect(model.acpAgent(id, for: vault)?.environment == ["MODE": "slow"])
        // Both copies still reach the stored value: the Keychain account depends on the agent, not on the scope.
        #expect(model.acpAgent(id)?.secretVariables == ["FAKE_API_KEY"])
        #expect(model.acpAgent(id, for: vault)?.secretVariables == ["FAKE_API_KEY"])
        #expect(model.secretAccount(agent: id, variable: "FAKE_API_KEY") == "acp.\(id).FAKE_API_KEY")
    }

    @Test func aSecretSavedInTheGlobalScopeStaysUsableInAVaultCopy() async throws {
        let model = model()
        let vault = UUID()
        let id = model.addACPAgent(named: "Mine")
        model.ensureOwnSettings(for: vault)
        var own = try #require(model.acpAgent(id, for: vault))
        own.environment = ["FAKE_API_KEY": "plain-own"]
        model.updateACPAgent(own, for: vault)
        #expect(await model.saveACPSecret(agent: id, variable: "FAKE_API_KEY", value: "top-secret"))
        #expect(model.acpAgent(id, for: vault)?.environment == [:])
        #expect(model.acpAgent(id, for: vault)?.secretVariables == ["FAKE_API_KEY"])
        #expect(model.acpAgent(id)?.secretVariables == ["FAKE_API_KEY"])
    }

    @Test func theSettingsSurviveARestart() {
        let store = MemoryAgentSettingsStore()
        let first = model(store)
        let id = first.addACPAgent(preset: ACPAgentCommand.presets[2])
        let second = model(store)
        #expect(second.settings.acpAgents.map(\.id) == [id])
    }

    @Test func oldSettingsWithoutAgentsStillLoad() throws {
        let data = Data(#"{"model":"claude-sonnet-5-5","excludedFolders":["Personal"]}"#.utf8)
        let settings = try JSONDecoder().decode(AgentSettings.self, from: data)
        #expect(settings.acpAgents.isEmpty)
        #expect(settings.excludedFolders == ["Personal"])
    }

    @Test func aStoredDefaultAgentIsKeptForTheFirstStartOnly() throws {
        let data = Data(#"{"acpAgents":[],"defaultAgentID":"codex"}"#.utf8)
        let settings = try JSONDecoder().decode(AgentSettings.self, from: data)
        #expect(settings.legacyDefaultAgentID == "codex")
        // It survives a save, so the panel can still use it; there is no way to set it any more.
        let again = try JSONDecoder().decode(AgentSettings.self, from: JSONEncoder().encode(settings))
        #expect(again.legacyDefaultAgentID == "codex")
        #expect(AgentSettings().legacyDefaultAgentID == nil)
    }

    @Test func secretsGoToTheSecretStoreAndNeverIntoTheSettings() async throws {
        let secrets = InMemorySecretStore()
        let store = MemoryAgentSettingsStore()
        let model = model(store, secrets: secrets)
        let id = model.addACPAgent(preset: ACPAgentCommand.presets[0])

        #expect(await model.saveACPSecret(agent: id, variable: "FAKE_API_KEY", value: "  top-secret-value\n"))
        #expect(
            try await secrets.secret(for: model.secretAccount(agent: id, variable: "FAKE_API_KEY"))
                == "top-secret-value")
        #expect(model.acpAgent(id)?.secretVariables == ["FAKE_API_KEY"])
        #expect(model.hasACPSecret(agent: id, variable: "FAKE_API_KEY"))
        let saved = try JSONEncoder().encode(store.load())
        #expect(String(bytes: saved, encoding: .utf8)?.contains("top-secret-value") == false)

        // The launch command carries the value; the setting does not.
        let command = await model.launchCommand(for: id)
        #expect(command?.environment["FAKE_API_KEY"] == "top-secret-value")
        #expect(model.acpAgent(id)?.environment["FAKE_API_KEY"] == nil)

        await model.removeACPSecret(agent: id, variable: "FAKE_API_KEY")
        #expect(try await secrets.secret(for: model.secretAccount(agent: id, variable: "FAKE_API_KEY")) == nil)
        #expect(model.acpAgent(id)?.secretVariables.isEmpty == true)
    }

    @Test func invalidSecretsAreRefused() async {
        let model = model()
        let id = model.addACPAgent(named: "Mine")
        #expect(await model.saveACPSecret(agent: id, variable: "bad name", value: "x") == false)
        #expect(await model.saveACPSecret(agent: id, variable: "KEY", value: "  ") == false)
        #expect(await model.saveACPSecret(agent: "unknown", variable: "KEY", value: "x") == false)
        #expect(model.acpAgent(id)?.secretVariables.isEmpty == true)
    }

    @Test func removingAnAgentRemovesItsSecretsAndTheDefault() async throws {
        let secrets = InMemorySecretStore()
        let model = model(secrets: secrets)
        let id = model.addACPAgent(preset: ACPAgentCommand.presets[0])
        model.update { $0.legacyDefaultAgentID = id }
        await model.saveACPSecret(agent: id, variable: "FAKE_API_KEY", value: "value")

        await model.removeACPAgent(id)
        #expect(model.settings.acpAgents.isEmpty)
        #expect(model.settings.legacyDefaultAgentID == nil)
        #expect(try await secrets.secret(for: model.secretAccount(agent: id, variable: "FAKE_API_KEY")) == nil)
    }

    @Test func variableNames() {
        #expect(AgentSettingsModel.isValidVariableName("ANTHROPIC_API_KEY"))
        #expect(AgentSettingsModel.isValidVariableName("_x1"))
        #expect(!AgentSettingsModel.isValidVariableName("1X"))
        #expect(!AgentSettingsModel.isValidVariableName("A B"))
        #expect(!AgentSettingsModel.isValidVariableName("A=B"))
        #expect(!AgentSettingsModel.isValidVariableName(""))
    }

    @Test func argumentsAreSplitLikeAShellWithoutExpandingAnything() {
        #expect(ACPArguments.parse("--acp  --model fast") == ["--acp", "--model", "fast"])
        #expect(ACPArguments.parse(#"--name "two words" 'single quoted'"#) == ["--name", "two words", "single quoted"])
        #expect(ACPArguments.parse(#"a\ b $HOME ~"#) == ["a b", "$HOME", "~"])
        #expect(ACPArguments.parse(#""" x"#) == ["", "x"])
        #expect(ACPArguments.parse("   ").isEmpty)
    }

    @Test func formattingAndParsingAgree() {
        let arguments = ["--acp", "two words", "it's", "", #"back\slash"#, #"quo"te"#]
        #expect(ACPArguments.parse(ACPArguments.format(arguments)) == arguments)
    }

    /// A secret store whose `setSecret` waits until the test lets it go.
    private actor SlowSecretStore: SecretStore {
        private var values: [String: String] = [:]
        private var entered: CheckedContinuation<Void, Never>?
        private var release: CheckedContinuation<Void, Never>?
        private var didEnter = false

        func waitUntilStoring() async {
            if didEnter { return }
            await withCheckedContinuation { entered = $0 }
        }
        func proceed() { release?.resume() }

        func secret(for account: String) async throws -> String? { values[account] }
        func setSecret(_ value: String, for account: String) async throws {
            didEnter = true
            entered?.resume()
            entered = nil
            await withCheckedContinuation { release = $0 }
            values[account] = value
        }
        func removeSecret(for account: String) async throws { values[account] = nil }
    }

    @Test func removingAnAgentWhileItsSecretIsStoredDoesNotTouchAnotherAgent() async throws {
        let store = SlowSecretStore()
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: store)
        let first = model.addACPAgent(preset: ACPAgentCommand(id: "first", name: "First", executable: "first-acp"))
        let second = model.addACPAgent(preset: ACPAgentCommand(id: "second", name: "Second", executable: "second-acp"))
        let saving = Task { await model.saveACPSecret(agent: second, variable: "KEY", value: "value") }
        await store.waitUntilStoring()
        // The agent before the one being saved is removed: its position in the list changes.
        await model.removeACPAgent(first)
        await store.proceed()
        #expect(await saving.value)
        #expect(model.settings.acpAgents.map(\.id) == [second])
        #expect(model.acpAgent(second)?.secretVariables == ["KEY"])
    }

    @Test func removingTheAgentWhileItsSecretIsStoredDropsTheSecret() async throws {
        let store = SlowSecretStore()
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: store)
        let id = model.addACPAgent(preset: ACPAgentCommand(id: "gone", name: "Gone", executable: "gone-acp"))
        let saving = Task { await model.saveACPSecret(agent: id, variable: "KEY", value: "value") }
        await store.waitUntilStoring()
        await model.removeACPAgent(id)
        await store.proceed()
        #expect(await saving.value == false)
        #expect(model.settings.acpAgents.isEmpty)
        #expect(try await store.secret(for: "acp.\(id).KEY") == nil)
    }
}
