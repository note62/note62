import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The model and the effort of an ACP agent (docs/08, "Model a úsilí") are offered for local agents only: a remote
/// agent is chosen with the model its server gives it, so the header shows no model button for it.
@MainActor
@Suite struct RemoteModelChoiceTests {
    private var options: [ScriptedACPAgent.ConfigOption] {
        [
            .init("model", "Model", category: "model", values: [("fast", "Fast"), ("deep", "Deep")], current: "fast"),
            .init(
                "effort", "Thinking", category: "thought_level", values: [("low", "Low"), ("high", "High")],
                current: "low"),
        ]
    }

    @Test func aRemoteAgentThatAnnouncesOptionsOffersNoModelChoice() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let agent = ScriptedACPAgent([[.text("One.")]], configOptions: options)
        setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hello"))
        #expect(setup.answers == ["One."])
        #expect(setup.panel.acpOptions.isEmpty)
        #expect(setup.panel.acpModelOption == nil)
        #expect(!setup.panel.offersACPModelChoice)
        #expect(setup.panel.acpModelTitle == nil)
        // Asking for a choice does nothing, and nothing is remembered for the vault.
        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(!agent.messages.contains { $0["method"]?.stringValue == "session/set_config_option" })
        let stored = setup.settings.settings(for: setup.session.vault.id)
        #expect(stored.acpOffers.isEmpty)
        #expect(stored.acpChoices.isEmpty)
    }

    @Test func theModelOfALocalAgentIsNotShownAfterSwitchingToARemoteOne() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        #expect(!setup.panel.offersACPModelChoice)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(setup.panel.acpModelTitle == nil)
        #expect(setup.panel.acpOptions.isEmpty)
    }
}
