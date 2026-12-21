import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The model and the effort of an ACP agent, over an agent played by a script (no process, no real agent).
@MainActor
@Suite struct AgentPanelACPModelTests {
    private let helper = AgentPanelACPTests()

    func setup(
        _ prompts: [[ScriptedACPAgent.Step]], configOptions: [ScriptedACPAgent.ConfigOption] = [],
        legacyModels: ScriptedACPAgent.LegacyModels? = nil
    ) async throws -> AgentPanelACPTests.Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let agent = ScriptedACPAgent(prompts, configOptions: configOptions, legacyModels: legacyModels)
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: agent.launcher, mcpServers: { _ in [] })
        return AgentPanelACPTests.Setup(
            folder: folder, session: session, settings: settings, agent: agent, panel: panel,
            launches: Launches())
    }

    var options: [ScriptedACPAgent.ConfigOption] {
        [
            .init("model", "Model", category: "model", values: [("fast", "Fast"), ("deep", "Deep")], current: "fast"),
            .init(
                "effort", "Thinking", category: "thought_level", values: [("low", "Low"), ("high", "High")],
                current: "low"),
        ]
    }

    @Test func anAgentWithoutOptionsShowsOnlyItsName() async throws {
        let setup = try await setup([[.text("Hi")]])
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.acpOptions.isEmpty)
        #expect(!setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "Fake Agent")
        // Choosing does nothing and asks the agent nothing.
        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(!setup.agent.messages.contains { $0["method"]?.stringValue == "session/set_config_option" })
    }

    @Test func theOptionsAppearWhenTheSessionStartsAndAChoiceIsSentAndRemembered() async throws {
        let setup = try await setup([[.text("One")], [.text("Two")]], configOptions: options)
        defer { helper.finish(setup) }
        #expect(setup.panel.acpModelTitle == "Fake Agent")  // before the agent starts there is nothing to choose from
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "Fast · Low")

        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(await eventually { setup.panel.acpModelOption?.currentValue == "deep" })
        #expect(setup.agent.outcomes.contains("config:model=deep"))
        #expect(setup.panel.acpModelTitle == "Deep · Low")
        #expect(setup.settings.settings(for: setup.session.vault.id).acpChoices["fake"]?["model"] == "deep")
    }

    @Test func aNewConversationStartsWithTheRememberedChoice() async throws {
        let setup = try await setup([[.text("One")], [.text("Two")]], configOptions: options)
        defer { helper.finish(setup) }
        setup.settings.updateSettings(for: setup.session.vault.id) {
            $0.acpChoices["fake"] = ["model": "deep", "effort": "high", "gone": "x"]
        }
        #expect(await helper.ask(setup, "Hello"))
        let configs: [String] = setup.agent.outcomes.filter { $0.hasPrefix("config:") }
        #expect(configs == ["config:model=deep", "config:effort=high"])
        #expect(setup.panel.acpModelTitle == "Deep · High")
    }

    @Test func aRememberedValueTheAgentDoesNotOfferIsSkipped() async throws {
        let setup = try await setup([[.text("One")]], configOptions: options)
        defer { helper.finish(setup) }
        setup.settings.updateSettings(for: setup.session.vault.id) { $0.acpChoices["fake"] = ["model": "retired"] }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.agent.outcomes.filter { $0.hasPrefix("config:") }.isEmpty)
        #expect(setup.panel.acpModelTitle == "Fast · Low")
    }

    @Test func onlyTheModelAndTheEffortAreOfferedNotTheSwitchesTheSubagentsTheModeOrThePermissions() async throws {
        // Not captured from a real agent: a shape built from the protocol (switches, subagents, a custom option).
        let crowded =
            options + [
                .init("fast_mode", "Fast", category: nil, values: [("off", "Off"), ("on", "On")], current: "off"),
                .init(
                    "agent", "Agent", category: nil, values: [("default", "Default"), ("x:y", "x:y")],
                    current: "default"),
                .init("custom", "Custom", category: "_custom", values: [("a", "A"), ("b", "B")], current: "a"),
                .init(
                    "perm", "Permissions", category: "permissions", values: [("off", "Manual"), ("on", "All")],
                    current: "off"),
                .init("mode", "Mode", category: "mode", values: [("a", "Agent"), ("b", "Plan")], current: "a"),
            ]
        let setup = try await setup([[.text("Hi")]], configOptions: crowded)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.acpChoiceOptions.map(\.id) == ["model", "effort"])
        #expect(setup.panel.acpModelTitle == "Fast · Low")
        // A hidden option is not set, not even when asked.
        setup.panel.selectACPChoice(option: "fast_mode", value: "on")
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.agent.outcomes.filter { $0.hasPrefix("config:") }.isEmpty)
        #expect(setup.panel.acpModelTitle == "Fast · Low")
    }

    @Test func aStoredChoiceOfAHiddenOptionIsNotSentToANewSession() async throws {
        let crowded =
            options + [
                .init("fast_mode", "Fast", category: nil, values: [("off", "Off"), ("on", "On")], current: "off")
            ]
        let setup = try await setup([[.text("Hi")]], configOptions: crowded)
        defer { helper.finish(setup) }
        setup.settings.updateSettings(for: setup.session.vault.id) {
            $0.acpChoices["fake"] = ["fast_mode": "on", "model": "deep"]
        }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.agent.outcomes.filter { $0.hasPrefix("config:") } == ["config:model=deep"])
    }

    @Test func aTierThatIsPartOfTheModelIsOfferedWhenTheAgentAnnouncesItAsTheEffort() async throws {
        // A tier next to the model (not captured from a real agent: the capture of Copilot had only `auto`).
        let tiered =
            options + [
                .init(
                    "tier", "Tier", category: "thought_level", values: [("standard", "Standard"), ("max", "Max")],
                    current: "standard"),
                .init(
                    "perm", "Permissions", category: "permissions", values: [("off", "Manual"), ("on", "All")],
                    current: "off"),
                .init("mode", "Mode", category: "mode", values: [("a", "Agent"), ("b", "Plan")], current: "a"),
            ]
        let setup = try await setup([[.text("Hi")]], configOptions: tiered)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.acpChoiceOptions.map(\.id) == ["model", "effort", "tier"])
        #expect(setup.panel.acpModelTitle == "Fast · Low · Standard")
        setup.panel.selectACPChoice(option: "tier", value: "max")
        #expect(await eventually { setup.panel.acpModelTitle == "Fast · Low · Max" })
        #expect(setup.agent.outcomes.contains("config:tier=max"))
    }

    @Test func anOptionWithOneValueIsAShownNotChosen() async throws {
        let single = [
            ScriptedACPAgent.ConfigOption(
                "model", "Model", category: "model", values: [("only", "Only")], current: "only")
        ]
        let setup = try await setup([[.text("One")]], configOptions: single)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(!setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "Only")
    }

    // MARK: The older `models`

    @Test func theOlderModelsAreOfferedChosenRememberedAndSetAgain() async throws {
        let legacy = ScriptedACPAgent.LegacyModels([("gpt-a", "GPT A"), ("gpt-b", "GPT B")], current: "gpt-a")
        let setup = try await setup([[.text("One")]], legacyModels: legacy)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "GPT A")
        #expect(setup.panel.acpEffortOption == nil)

        setup.panel.selectACPChoice(option: "model", value: "gpt-b")
        #expect(await eventually { setup.panel.acpModelOption?.currentValue == "gpt-b" })
        #expect(setup.agent.outcomes.contains("model:gpt-b"))
        #expect(setup.settings.settings(for: setup.session.vault.id).acpChoices["fake"]?["model"] == "gpt-b")

        // A new session of the same agent starts with the remembered model.
        let next = try await self.setup([[.text("Two")]], legacyModels: legacy)
        defer { helper.finish(next) }
        next.settings.updateSettings(for: next.session.vault.id) { $0.acpChoices["fake"] = ["model": "gpt-b"] }
        #expect(await helper.ask(next, "Hello"))
        #expect(next.agent.outcomes.contains("model:gpt-b"))
        #expect(next.panel.acpModelTitle == "GPT B")
    }

    @Test func theOptionsOfTheAgentWinOverTheOlderModels() async throws {
        let legacy = ScriptedACPAgent.LegacyModels([("gpt-a", "GPT A")], current: "gpt-a")
        let setup = try await setup([[.text("One")]], configOptions: options, legacyModels: legacy)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.acpModelTitle == "Fast · Low")
        #expect(setup.panel.acpModelOption?.choices.map(\.value) == ["fast", "deep"])
    }

    @Test func anAgentWithoutSetModelHidesTheChoiceQuietly() async throws {
        let legacy = ScriptedACPAgent.LegacyModels(
            [("gpt-a", "GPT A"), ("gpt-b", "GPT B")], current: "gpt-a", knowsSetModel: false)
        let setup = try await setup([[.text("One")]], legacyModels: legacy)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.offersACPModelChoice)
        setup.panel.selectACPChoice(option: "model", value: "gpt-b")
        #expect(await eventually { !setup.panel.offersACPModelChoice })
        #expect(setup.panel.acpModelTitle == "Fake Agent")
        #expect(setup.settings.settings(for: setup.session.vault.id).acpChoices["fake"] == nil)
        #expect(setup.panel.entries.allSatisfy { if case .failure = $0.kind { false } else { true } })
    }
}
