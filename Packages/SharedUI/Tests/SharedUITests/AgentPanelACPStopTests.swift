import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// Stop is not held up by a change of the model or the effort the agent does not answer.
@MainActor
@Suite struct AgentPanelACPStopTests {
    private let base = AgentPanelACPModelTests()
    private let helper = AgentPanelACPTests()

    private func prompts(_ setup: AgentPanelACPTests.Setup) -> Int {
        setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }.count
    }

    @Test func stopDoesNotWaitForAPendingChangeOfAnOption() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        #expect(await helper.ask(setup, "Hello"))
        setup.agent.stallsConfigChanges = true
        setup.panel.selectACPChoice(option: "model", value: "deep")
        #expect(await eventually { setup.agent.outcomes.contains("config-stalled") })

        _ = await helper.ask(setup, "Again", wait: false)
        #expect(setup.panel.isRunning)
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        // Nothing was sent to the agent.
        #expect(prompts(setup) == 1)
    }

    @Test func stopDoesNotWaitForTheRememberedChoicesOfANewSession() async throws {
        let setup = try await base.setup([[.text("One")]], configOptions: base.options)
        defer { helper.finish(setup) }
        setup.settings.updateSettings(for: setup.session.vault.id) { $0.acpChoices["fake"] = ["model": "deep"] }
        setup.agent.stallsConfigChanges = true
        _ = await helper.ask(setup, "Hello", wait: false)
        #expect(await eventually { setup.agent.outcomes.contains("config-stalled") })
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(prompts(setup) == 0)
    }
}
