import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The model and the effort of an ACP agent, over an agent played by a script (no process, no real agent).
@MainActor
@Suite struct AgentPanelACPModelTests {
    private let helper = AgentPanelACPTests()

    private var options: [ScriptedACPAgent.ConfigOption] {
        [
            .init("model", "Model", category: "model", values: [("fast", "Fast"), ("deep", "Deep")], current: "fast"),
            .init(
                "effort", "Thinking", category: "thought_level", values: [("low", "Low"), ("high", "High")],
                current: "low"),
        ]
    }

    @Test func anAgentWithoutOptionsShowsOnlyItsName() async throws {
        let setup = try await helper.setup([[.text("Hi")]])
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
        let setup = try await helper.setup([[.text("One")], [.text("Two")]], configOptions: options)
        defer { helper.finish(setup) }
        #expect(setup.panel.acpModelTitle == "Fake Agent")  // before the agent starts there is nothing to choose from
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "Fast · Low")

        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(await eventually { setup.panel.acpModelOption?.currentValue == "deep" })
        #expect(setup.agent.outcomes.contains("config:model=deep"))
        #expect(setup.panel.acpModelTitle == "Deep · Low")
        #expect(setup.settings.settings.acpChoices["fake"]?["model"] == "deep")
    }

    @Test func aNewConversationStartsWithTheRememberedChoice() async throws {
        let setup = try await helper.setup([[.text("One")], [.text("Two")]], configOptions: options)
        defer { helper.finish(setup) }
        setup.settings.updateSettings(for: setup.session.vault.id) {
            $0.acpChoices["fake"] = ["model": "deep", "effort": "high", "gone": "x"]
        }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.agent.outcomes.filter { $0.hasPrefix("config:") } == ["config:model=deep", "config:effort=high"])
        #expect(setup.panel.acpModelTitle == "Deep · High")
    }

    @Test func aRememberedValueTheAgentDoesNotOfferIsSkipped() async throws {
        let setup = try await helper.setup([[.text("One")]], configOptions: options)
        defer { helper.finish(setup) }
        setup.settings.updateSettings(for: setup.session.vault.id) { $0.acpChoices["fake"] = ["model": "retired"] }
        #expect(await helper.ask(setup, "Hello"))
        #expect(setup.agent.outcomes.filter { $0.hasPrefix("config:") }.isEmpty)
        #expect(setup.panel.acpModelTitle == "Fast · Low")
    }

    @Test func theOptionsGoWithTheConversation() async throws {
        let setup = try await helper.setup([[.text("One")]], configOptions: options)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(!setup.panel.acpOptions.isEmpty)
        setup.panel.newConversation()
        #expect(setup.panel.acpOptions.isEmpty)
    }

    @Test func anOptionWithOneValueIsAShownNotChosen() async throws {
        let single = [
            ScriptedACPAgent.ConfigOption(
                "model", "Model", category: "model", values: [("only", "Only")], current: "only")
        ]
        let setup = try await helper.setup([[.text("One")]], configOptions: single)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        #expect(!setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == "Only")
    }
}
