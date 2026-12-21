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
        let offers = old.settings.settings(for: old.session.vault.id).acpOffers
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
        #expect(setup.settings.settings(for: setup.session.vault.id).acpChoices["fake"]?["model"] == "deep")
        #expect(setup.panel.acpModelTitle == "Deep · Low")
        #expect(setup.agent.outcomes.isEmpty)
        // A value the agent never offered is ignored.
        setup.panel.selectACPChoice(option: "model", value: "nope")
        #expect(setup.settings.settings(for: setup.session.vault.id).acpChoices["fake"]?["model"] == "deep")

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
        #expect(
            setup.settings.settings(for: setup.session.vault.id).acpOffers["fake"]?.map(\.id) == ["model", "effort"])
        setup.panel.newConversation()
        #expect(setup.panel.acpModelTitle == "Fast · Low")
    }

    @Test func anOldRememberedOfferWithAutoTwiceShowsOneAutoAndNoHiddenOption() async throws {
        // The offer an older version saved for Copilot: `auto` twice, and a switch that is not offered any more.
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        let json = """
            [{"id": "model", "name": "Model", "category": "model", "currentValue": "auto",
              "choices": [{"value": "auto", "name": "Auto"}, {"value": "auto", "name": "Auto", "detail": "Auto"}]},
             {"id": "fast_mode", "name": "Fast", "currentValue": "off",
              "choices": [{"value": "off", "name": "Off"}, {"value": "on", "name": "On"}]}]
            """
        let stale = try JSONDecoder().decode([ACPConfigOption].self, from: Data(json.utf8))
        setup.settings.updateSettings(for: setup.session.vault.id) { $0.acpOffers["fake"] = stale }
        #expect(setup.panel.acpModelOption?.choices.map(\.value) == ["auto"])
        #expect(setup.panel.acpChoiceOptions.isEmpty)
        #expect(!setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "Auto")
    }

    @Test func theFirstUseWithoutAnOfferShowsOnlyTheName() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        #expect(setup.panel.acpModelTitle == "Fake Agent")
        #expect(!setup.panel.offersACPModelChoice)
        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(setup.settings.settings(for: setup.session.vault.id).acpChoices["fake"] == nil)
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
        #expect(setup.settings.settings(for: setup.session.vault.id).acpOffers["other"] == nil)
    }

    @Test func optionsPreparedForAnAgentTheUserLeftAreNotAnnounced() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        setup.settings.addACPAgent(preset: ACPAgentCommand(id: "other", name: "Other", executable: "other-acp"))
        setup.panel.selectBackend(.acp("fake"))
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
        #expect(setup.settings.settings(for: setup.session.vault.id).acpOffers["other"] == nil)
        #expect(setup.panel.acpModelTitle == "Other")
    }

    @Test func theOfferIsKeptInTheSettingsOfTheVaultOnly() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        let vault = setup.session.vault.id
        #expect(setup.panel.acpOptions.isEmpty)
        #expect(await helper.ask(setup, "Hello"))
        // The first change gives the vault its own settings, and the offer is in them.
        #expect(setup.settings.usesOwnSettings(vault))
        #expect(setup.settings.override(for: vault)?.acpOffers["fake"]?.map(\.id) == ["model", "effort"])
        #expect(setup.settings.settings.acpOffers["fake"] == nil)
        // Another vault does not get it, and the panel of this one shows it after a restart.
        #expect(setup.settings.settings(for: UUID()).acpOffers["fake"] == nil)
        #expect(setup.panel.acpOptions.map(\.id) == ["model", "effort"])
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

    @Test func aRetryGoesWithTheModelThatWasChosen() async throws {
        let setup = try await base.setup(
            [[.text("Half"), .fail(code: -32000, message: "Busy")], [.text("Fine.")]], configOptions: base.options)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Go"))
        // The agent announced its options with the first (failed) turn; the user chooses between the turns.
        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(await eventually { setup.panel.acpModelOption?.currentValue == "deep" })
        let failed = setup.panel.entries.last { if case .failure = $0.kind { true } else { false } }
        #expect(setup.panel.canRetry(failure: try #require(failed).id))

        setup.panel.retryLastMessage()
        #expect(
            await eventually {
                !setup.panel.isRunning && setup.panel.entries.contains { $0.kind == .assistant(text: "Fine.") }
            })
        let prompts = setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }
        #expect(prompts.count == 2)
        // The change was made once, before the retried message, and nothing set the model back.
        #expect(setup.agent.outcomes.filter { $0.hasPrefix("config:") } == ["config:model=deep"])
        #expect(setup.panel.acpModelTitle == "Deep · Low")
        #expect(setup.settings.settings(for: setup.session.vault.id).acpChoices["fake"]?["model"] == "deep")
    }
}
