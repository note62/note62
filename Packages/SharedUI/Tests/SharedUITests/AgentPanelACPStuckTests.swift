import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// An agent that floods, ignores the stop button or never answers must not hold the application up (docs/08,
/// "Zaseknutí agenta"). The agent is a script; no process is started.
@MainActor
@Suite struct AgentPanelACPStuckTests {
    private let base = AgentPanelACPTests()
    private let reject = ScriptedACPAgent.Choice("no", "Reject", "reject_once")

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

        let started = Date()
        setup.panel.cancel()
        #expect(await eventually(timeout: 5) { !setup.panel.isRunning })
        #expect(await eventually(timeout: 5) { setup.agent.terminationCount == 1 })
        #expect(Date().timeIntervalSince(started) < 5)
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

    @Test func anAgentThatKeepsAskingAfterEveryRefusalIsStopped() async throws {
        let ask = ScriptedACPAgent.Step.permission(
            title: "cp -r Other/ .", options: [reject], kind: "execute", rawInput: ["command": "cp -r Other/ ."])
        let setup = try await base.setup([Array(repeating: ask, count: 40)], permission: .drafts)
        defer { base.finish(setup) }
        setup.panel.acp.configureClient = { $0.permissionRequestLimit = 10 }
        #expect(await base.ask(setup, "Copy the notes"))

        #expect(notices(setup.panel).contains(.turnLimit))
        let answered = setup.agent.outcomes.filter { $0 == "permission:no" }.count
        #expect(answered == 10)
        #expect(setup.agent.outcomes.filter { $0 == "permission:cancelled" }.count == 30)
        // The person sees one note about the refusals, not forty.
        #expect(notices(setup.panel).filter { if case .agentWriteRefused = $0 { true } else { false } }.count == 1)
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

    @Test func manyChangedNotesAreShownWithoutTheMainActorWaiting() async throws {
        let writes = (0..<300).map {
            ScriptedACPAgent.Step.ownWrite(path: "Copied/Note \($0).md", content: "# \($0)\n")
        }
        let setup = try await base.setup([writes])
        defer { base.finish(setup) }
        let started = Date()
        #expect(await base.ask(setup, "Copy the notes"))
        #expect(
            await eventually {
                setup.panel.entries.filter { if case .fileChange = $0.kind { true } else { false } }.count == 300
            })
        #expect(Date().timeIntervalSince(started) < 15)
    }
}
