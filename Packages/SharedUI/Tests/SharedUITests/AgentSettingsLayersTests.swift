import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

@MainActor
@Suite struct AgentSettingsLayersTests {
    private let vaultA = UUID()
    private let vaultB = UUID()

    private func model(_ store: any AgentSettingsStore = MemoryAgentSettingsStore()) -> AgentSettingsModel {
        AgentSettingsModel(store: store, secrets: InMemorySecretStore())
    }

    // MARK: The stored form and the migration

    @Test func settingsOfAnOlderVersionGetTheNewDefaults() throws {
        // What the app stored before the instructions, the permission and the list of switched off agents existed.
        let legacy = """
            {"model":"claude-opus-5-5","excludedFolders":["Personal"],"acpAgents":[{"id":"claude","name":"Claude",\
            "executable":"claude-code-acp"}],"defaultAgentID":"claude","provider":"gemini",\
            "providerModels":{"gemini":"gemini-x"}}
            """
        let settings = try JSONDecoder().decode(AgentSettings.self, from: Data(legacy.utf8))
        #expect(settings.model == "claude-opus-5-5")
        #expect(settings.excludedFolders == ["Personal"])
        #expect(settings.acpAgents.map(\.id) == ["claude"])
        #expect(settings.defaultAgentID == "claude")
        #expect(settings.provider == .gemini)
        #expect(settings.providerModels == ["gemini": "gemini-x"])
        #expect(settings.instructions == nil)
        #expect(settings.permission == .drafts)
        #expect(settings.disabledAgents.isEmpty)
    }

    @Test func theUserDefaultsKeyOfTheOldVersionIsTheGlobalSettings() throws {
        let suite = "note62.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = #"{"model":"claude-opus-5-5","excludedFolders":["Personal"]}"#
        defaults.set(Data(legacy.utf8), forKey: "agentSettings")

        let model = model(UserDefaultsAgentSettingsStore(defaults: defaults))
        #expect(model.settings.model == "claude-opus-5-5")
        #expect(model.settings.excludedFolders == ["Personal"])
        // No vault has settings of its own yet: every vault uses the global ones.
        #expect(model.settings(for: vaultA).model == "claude-opus-5-5")
        #expect(!model.usesOwnSettings(vaultA))
    }

    @Test func settingsOfAVaultSurviveARestartAndNeverTouchTheGlobalOnes() throws {
        let suite = "note62.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = model(UserDefaultsAgentSettingsStore(defaults: defaults))
        first.setModel("claude-opus-5-5")
        first.setUsesOwnSettings(true, for: vaultA)
        first.setPermission(.read, for: vaultA)
        first.setInstructions("Answer in verse.", for: vaultA)

        let second = model(UserDefaultsAgentSettingsStore(defaults: defaults))
        #expect(second.settings.permission == .drafts)
        #expect(second.settings.instructions == nil)
        #expect(second.settings(for: vaultA).permission == .read)
        #expect(second.settings(for: vaultA).instructions == "Answer in verse.")
        // The copy started from the global model.
        #expect(second.settings(for: vaultA).model == "claude-opus-5-5")
        #expect(second.settings(for: vaultB).permission == .drafts)
    }

    // MARK: Layers

    @Test func aVaultWithoutSettingsOfItsOwnFollowsTheGlobalOnes() {
        let model = model()
        #expect(model.settings(for: vaultA) == model.settings)
        model.setPermission(.drafts)
        #expect(model.settings(for: vaultA).permission == .drafts)
        #expect(model.settings(for: nil).permission == .drafts)
        // Without an own override a change for the vault is a change of the global settings.
        model.setPermission(.read, for: vaultA)
        #expect(model.settings.permission == .read)
    }

    @Test func switchingToOwnSettingsCopiesAndSwitchingBackDropsThem() {
        let model = model()
        model.setModel("claude-opus-5-5")
        model.addExcludedFolder("Personal")
        model.setUsesOwnSettings(true, for: vaultA)
        #expect(model.usesOwnSettings(vaultA))
        #expect(model.settings(for: vaultA).excludedFolders == ["Personal"])

        // A change of the vault stays in the vault, a change of the global ones stays global.
        model.setPermission(.read, for: vaultA)
        model.setPermission(.drafts)
        #expect(model.settings(for: vaultA).permission == .read)
        #expect(model.settings.permission == .drafts)

        let revision = model.overrideRevision
        model.setUsesOwnSettings(false, for: vaultA)
        #expect(!model.usesOwnSettings(vaultA))
        #expect(model.settings(for: vaultA).permission == .drafts)
        #expect(model.overrideRevision > revision)
        // Switching to what it already is changes nothing.
        let after = model.overrideRevision
        model.setUsesOwnSettings(false, for: vaultA)
        #expect(model.overrideRevision == after)
    }

    @Test func theAgentsOfThePanelCanBeSwitchedOffPerVault() {
        let model = model()
        let codex = AgentChoiceKey.acp("codex")
        model.setUsesOwnSettings(true, for: vaultA)
        model.setAgent(codex, enabled: false, for: vaultA)
        #expect(!model.settings(for: vaultA).isAgentEnabled(codex))
        #expect(model.settings(for: vaultB).isAgentEnabled(codex))
        model.setAgent(codex, enabled: false, for: vaultA)
        #expect(model.settings(for: vaultA).disabledAgents == [codex])
        model.setAgent(codex, enabled: true, for: vaultA)
        #expect(model.settings(for: vaultA).isAgentEnabled(codex))
        #expect(AgentChoiceKey.api(.ollama) == "api:ollama")
    }

    // MARK: Instructions and permission

    @Test func theInstructionsAreTrimmedLimitedAndTheDefaultComesBack() {
        let model = model()
        #expect(AgentInstructions.effective(model.settings) == AgentInstructions.defaultText)
        model.setInstructions("  Be brief.\n")
        #expect(model.settings.instructions == "Be brief.")
        #expect(AgentInstructions.effective(model.settings) == "Be brief.")

        model.setInstructions(String(repeating: "x", count: AgentInstructions.characterLimit + 50))
        #expect(model.settings.instructions?.count == AgentInstructions.characterLimit)

        model.setInstructions("   ")
        #expect(model.settings.instructions == nil)
        model.setInstructions("Be brief.")
        model.setInstructions(AgentInstructions.defaultText)
        #expect(model.settings.instructions == nil)
    }

    @Test func theDefaultInstructionsDescribeNote62() {
        let text = AgentInstructions.defaultText
        for word in ["Markdown", "Tasks", "[[Note name]]", "confirms"] { #expect(text.contains(word)) }
        #expect(text.count < AgentInstructions.characterLimit)
    }

    @Test func theReadLevelOffersNoProposals() {
        #expect(!AgentPermissionLevel.read.allowsProposals)
        #expect(AgentPermissionLevel.drafts.allowsProposals)
        #expect(AgentPermissionLevel.write.allowsProposals)
    }

    @Test func aSettingOfAnUnknownLevelFallsBackToTheDefault() throws {
        let settings = try JSONDecoder().decode(AgentSettings.self, from: Data(#"{"permission":"root"}"#.utf8))
        #expect(settings.permission == .drafts)
    }

    @Test func theAddressFieldWritesOnlyWhatWasEditedInTheScopeItWasLoadedFor() throws {
        let model = model()
        let vault = vaultA
        #expect(model.setOllamaURL("http://localhost:1234", vault: nil))
        model.setUsesOwnSettings(true, for: vault)
        #expect(model.setOllamaURL("http://localhost:5678", vault: vault))
        // The field was loaded for the custom scope; the person switches to Default, the field goes away.
        model.setUsesOwnSettings(false, for: vault)
        #expect(
            model.commitOllamaURL(
                "http://localhost:5678", loadedText: "http://localhost:5678", loadedOwnSettings: true, vault: vault)
                == nil)
        #expect(
            model.commitOllamaURL("", loadedText: "http://localhost:5678", loadedOwnSettings: true, vault: vault) == nil
        )
        #expect(model.ollamaURL.absoluteString == "http://localhost:1234")
        // An edited field in the scope it was loaded for is written; an untouched one is not.
        #expect(
            model.commitOllamaURL("http://localhost:9", loadedText: "", loadedOwnSettings: false, vault: vault) == true)
        #expect(model.ollamaURL(vault: vault).absoluteString == "http://localhost:9")
        #expect(
            model.commitOllamaURL(
                "http://localhost:9", loadedText: "http://localhost:9", loadedOwnSettings: false, vault: vault) == nil)
    }

    @Test func theAgentListProviderModelsAndOllamaFollowTheScopeOfTheVault() async throws {
        let model = model()
        let vault = UUID()
        let preset = ACPAgentCommand.presets[0]
        model.addACPAgent(preset: preset)
        model.setUsesOwnSettings(true, for: vault)

        // The vault starts with a copy of the global list; a duplicate preset gets a new ID there only.
        #expect(model.addACPAgent(preset: preset, for: vault) == "\(preset.id)-2")
        model.setDefaultAgent("\(preset.id)-2", for: vault)
        #expect(model.settings(for: vault).defaultAgentID == "\(preset.id)-2")
        #expect(model.settings.defaultAgentID == nil)
        #expect(model.settings.acpAgents.map(\.id) == [preset.id])

        var agent = try #require(model.acpAgent("\(preset.id)-2", for: vault))
        agent.executable = "mine"
        model.updateACPAgent(agent, for: vault)
        #expect(model.acpAgent("\(preset.id)-2", for: vault)?.executable == "mine")
        #expect(model.acpAgent("\(preset.id)-2") == nil)

        await model.removeACPAgent("\(preset.id)-2", for: vault)
        #expect(model.settings(for: vault).acpAgents.map(\.id) == [preset.id])
        #expect(model.settings(for: vault).defaultAgentID == nil)

        model.setModel("gpt-x", for: .openAI, vault: vault)
        model.setModel("claude-x", for: .anthropic, vault: vault)
        #expect(model.model(for: .openAI, vault: vault) == "gpt-x")
        #expect(model.model(for: .openAI) == ProviderKind.openAI.defaultModel)
        #expect(model.model(for: .anthropic) != "claude-x")

        #expect(model.setOllamaURL("http://localhost:1234", vault: vault))
        #expect(!model.setOllamaURL("http://example.com", vault: vault))
        #expect(model.ollamaURL(vault: vault).absoluteString == "http://localhost:1234")
        #expect(model.ollamaURL == ProviderKind.ollama.defaultBaseURL)
        // Without settings of its own the vault edits the global ones.
        model.setModel("gpt-y", for: .openAI, vault: UUID())
        #expect(model.model(for: .openAI) == "gpt-y")
    }

    @Test func theSecretsOfAnAgentStayWhileAnotherScopeStillHasIt() async throws {
        let model = model()
        let vault = UUID()
        let id = model.addACPAgent(preset: ACPAgentCommand.presets[0])
        #expect(await model.saveACPSecret(agent: id, variable: "KEY", value: "secret"))
        model.setUsesOwnSettings(true, for: vault)

        // The vault has a copy of the agent: removing the global one keeps the secret.
        await model.removeACPAgent(id)
        #expect(model.acpAgent(id, for: vault)?.secretVariables == ["KEY"])
        #expect(model.hasACPSecret(agent: id, variable: "KEY"))

        // Removing the last copy removes it.
        await model.removeACPAgent(id, for: vault)
        #expect(!model.hasACPSecret(agent: id, variable: "KEY"))
    }

    @Test func agentsMadeInDifferentScopesNeverShareAnID() {
        let model = model()
        let vault = UUID()
        model.setUsesOwnSettings(true, for: vault)
        let own = model.addACPAgent(named: "Mine", for: vault)
        let global = model.addACPAgent(named: "Other")
        #expect(own != global)
    }
}
