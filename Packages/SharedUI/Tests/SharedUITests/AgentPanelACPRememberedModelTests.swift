import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The options (the model, the effort) an ACP agent announced are remembered, so the panel offers them without a
/// running session: after another conversation, after a restart.
@MainActor
@Suite struct AgentPanelACPRememberedModelTests {
    private let base = AgentPanelACPModelTests()
    private let helper = AgentPanelACPTests()

    @Test func switchingTheConversationKeepsTheOffer() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        setup.panel.newConversation()
        #expect(setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "Fast · Low")
    }

    /// A panel of a new run of the application: the settings (with the remembered offer) are the only thing it has.
    private func restarted(
        from old: AgentPanelACPTests.Setup, _ prompts: [[ScriptedACPAgent.Step]],
        legacyModels: ScriptedACPAgent.LegacyModels? = nil
    ) async throws -> AgentPanelACPTests.Setup {
        let next = try await base.setup(
            prompts, configOptions: legacyModels == nil ? base.options : [], legacyModels: legacyModels)
        let offers = old.settings.settings.acpOffers
        next.settings.updateSettings(for: next.session.vault.id) { $0.acpOffers = offers }
        return next
    }

    @Test func aChoiceWithoutASessionIsRememberedAndTheNewSessionStartsWithIt() async throws {
        let first = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(first) }
        #expect(await helper.ask(first, "Hello"))
        let setup = try await restarted(from: first, [[.text("Two")]])
        defer { helper.finish(setup) }
        #expect(setup.panel.acpModelTitle == "Fast · Low")
        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(setup.settings.settings.acpChoices["fake"]?["model"] == "deep")
        #expect(setup.panel.acpModelTitle == "Deep · Low")
        #expect(setup.agent.outcomes.isEmpty)
        // A value the agent never offered is ignored.
        setup.panel.selectACPChoice(option: "model", value: "nope")
        #expect(setup.settings.settings.acpChoices["fake"]?["model"] == "deep")

        #expect(await helper.ask(setup, "Again"))
        #expect(setup.agent.outcomes.contains("config:model=deep"))
        #expect(setup.panel.acpModelTitle == "Deep · Low")
    }

    @Test func theOfferSurvivesARestartOfThePanel() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        let restarted = AgentPanelModel(
            session: setup.session, settings: setup.settings, acpLauncher: setup.agent.launcher,
            mcpServers: { _ in [] })
        #expect(restarted.offersACPModelChoice)
        #expect(restarted.acpModelTitle == "Fast · Low")
    }

    @Test func theAnnouncedOptionsReplaceTheRememberedOnes() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        let json = """
            {"id": "model", "name": "Model", "category": "model", "currentValue": "old",
             "choices": [{"value": "old", "name": "Old"}, {"value": "older", "name": "Older"}]}
            """
        let stale = try JSONDecoder().decode(ACPConfigOption.self, from: Data(json.utf8))
        setup.settings.updateSettings(for: setup.session.vault.id) { $0.acpOffers["fake"] = [stale] }
        #expect(setup.panel.acpModelTitle == "Old")
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.acpModelOption?.choices.map(\.value) == ["fast", "deep"])
        #expect(setup.settings.settings.acpOffers["fake"]?.map(\.id) == ["model", "effort"])
        setup.panel.newConversation()
        #expect(setup.panel.acpModelTitle == "Fast · Low")
    }

    @Test func theFirstUseWithoutAnOfferShowsOnlyTheName() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        #expect(setup.panel.acpModelTitle == "Fake Agent")
        #expect(!setup.panel.offersACPModelChoice)
        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(setup.settings.settings.acpChoices["fake"] == nil)
    }

    @Test func anotherAgentDoesNotGetTheOffer() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        setup.settings.addACPAgent(preset: ACPAgentCommand(id: "other", name: "Other", executable: "other-acp"))
        #expect(await helper.ask(setup, "Hello"))
        setup.panel.selectBackend(.acp("other"))
        #expect(!setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpOptions.isEmpty)
        #expect(setup.panel.acpModelTitle == "Other")
        #expect(setup.settings.settings.acpOffers["other"] == nil)
    }

    @Test func optionsPreparedForAnAgentTheUserLeftAreNotAnnounced() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        setup.settings.addACPAgent(preset: ACPAgentCommand(id: "other", name: "Other", executable: "other-acp"))
        // The user chooses another agent while the session of the first one is still being set up.
        var switched = false
        setup.panel.acp.optionsGate = {
            guard !switched else { return }
            switched = true
            setup.panel.selectBackend(.acp("other"))
        }
        _ = await helper.ask(setup, "Hello", wait: false)
        #expect(await eventually { switched && !setup.panel.isRunning })
        #expect(setup.panel.acpOptions.isEmpty)
        #expect(setup.settings.settings.acpOffers["other"] == nil)
        #expect(setup.panel.acpModelTitle == "Other")
    }

    @Test func anotherVaultWithItsOwnSettingsDoesNotGetTheOffer() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        setup.settings.setUsesOwnSettings(true, for: setup.session.vault.id)
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.settings.override(for: setup.session.vault.id)?.acpOffers["fake"] != nil)
        #expect(setup.settings.settings.acpOffers["fake"] == nil)
        let other = try await base.setup([[.text("Two")]], configOptions: base.options)
        defer { helper.finish(other) }
        #expect(other.panel.acpOptions.isEmpty)
    }

    @Test func theOlderModelsAreRememberedToo() async throws {
        let legacy = ScriptedACPAgent.LegacyModels([("gpt-a", "GPT A"), ("gpt-b", "GPT B")], current: "gpt-a")
        let first = try await base.setup([[.text("One")]], legacyModels: legacy)
        defer { helper.finish(first) }
        #expect(await helper.ask(first, "Hello"))
        let setup = try await restarted(from: first, [[.text("Two")]], legacyModels: legacy)
        defer { helper.finish(setup) }
        #expect(setup.panel.offersACPModelChoice)
        setup.panel.selectACPChoice(option: "model", value: "gpt-b")
        #expect(setup.panel.acpModelTitle == "GPT B")
        #expect(await helper.ask(setup, "Again"))
        #expect(setup.agent.outcomes.contains("model:gpt-b"))
    }
}
