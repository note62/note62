import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// An agent that ignores the stop button or never answers must not hold the application up (docs/08,
/// "Zaseknutí agenta"). The agent is a script; no process is started.
@MainActor
@Suite struct AgentPanelACPStuckTests {
    private let base = AgentPanelACPTests()

    private func notices(_ panel: AgentPanelModel) -> [AgentNotice] {
        panel.entries.compactMap { if case .notice(let notice) = $0.kind { notice } else { nil } }
    }

    private func failures(_ panel: AgentPanelModel) -> [AgentFailure] {
        panel.entries.compactMap { if case .failure(let failure) = $0.kind { failure } else { nil } }
    }

    @Test func stopEndsAnAgentThatIgnoresItAndItsProcessWithinSeconds() async throws {
        let setup = try await base.setup([[.stuck]])
        defer { base.finish(setup) }
        setup.panel.acp.configureClient = { $0.cancelGrace = .milliseconds(200) }
        #expect(await base.ask(setup, "Copy the notes", wait: false))
        #expect(await eventually { setup.agent.messages.contains { $0["method"]?.stringValue == "session/prompt" } })

        // "Within seconds" is the limit of both waits (`eventually` counts only the time in which the main actor
        // ran, so a loaded machine does not eat it up); the grace of the client is 200 ms. A wall clock around them
        // measured the load of the machine, not the agent.
        setup.panel.cancel()
        #expect(await eventually(timeout: 5) { !setup.panel.isRunning })
        #expect(await eventually(timeout: 5) { setup.agent.terminationCount == 1 })
        #expect(setup.panel.acp.run == nil)
        #expect(notices(setup.panel).contains(.cancelled))
        // The person is told why the agent is gone.
        #expect(await eventually { !failures(setup.panel).isEmpty })
    }

    @Test func aNewConversationEndsAStuckAgentAtOnce() async throws {
        let setup = try await base.setup([[.stuck]])
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Copy the notes", wait: false))
        #expect(await eventually { setup.agent.messages.contains { $0["method"]?.stringValue == "session/prompt" } })

        setup.panel.newConversation()
        #expect(!setup.panel.isRunning)
        #expect(setup.panel.entries.isEmpty)
        #expect(await eventually(timeout: 5) { setup.agent.terminationCount == 1 })
    }

    @Test func closingThePanelEndsAStuckAgent() async throws {
        let setup = try await base.setup([[.stuck]])
        defer { setup.session.stop() }
        #expect(await base.ask(setup, "Copy the notes", wait: false))
        #expect(await eventually { setup.agent.messages.contains { $0["method"]?.stringValue == "session/prompt" } })

        setup.panel.shutdown()
        #expect(await eventually(timeout: 5) { setup.agent.terminationCount == 1 })
    }

    @Test func manyEventsDoNotWalkTheTreeOfTheVaultEachTime() async throws {
        let calls = (0..<200).map {
            ScriptedACPAgent.Step.toolCall(
                id: "t\($0)", title: "Read Garden.md", kind: "read", status: "completed",
                rawInput: ["file_path": "Garden.md"])
        }
        let setup = try await base.setup([calls])
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Read it"))
        let reads = setup.panel.protectedReads
        #expect(reads > 0 && reads < 20, "the protected places were read \(reads) times for 200 events")
    }
}
