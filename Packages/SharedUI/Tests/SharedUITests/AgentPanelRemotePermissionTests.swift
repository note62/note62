import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// A remote agent's requests for permission come through the same cards and the same level as a local one's
/// (docs/08, "Zápis mimo Note62"): the level and the command guard do not depend on where the agent runs.
@MainActor @Suite struct AgentPanelRemotePermissionTests {
    private let allow = ScriptedACPAgent.Choice("yes", "Allow", "allow_once")
    private let reject = ScriptedACPAgent.Choice("no", "Reject", "reject_once")

    private func cards(_ setup: RemoteSetup) -> [AgentPermissionCard] {
        setup.panel.entries.compactMap { if case .permission(let card) = $0.kind { card } else { nil } }
    }

    @Test func atDraftsARemoteAgentsWritesAreRefusedBeforeThePersonSeesACard() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setPermission(.drafts)
        let agent = ScriptedACPAgent([
            [
                .permission(title: "Edit Garden.md", options: [allow, reject], kind: "edit"),
                .permission(
                    title: "echo x > Garden.md", options: [allow, reject], kind: "execute",
                    rawInput: ["command": "echo x > Garden.md"]),
            ]
        ])
        _ = setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Edit it"))
        #expect(agent.outcomes == ["permission:no", "permission:no"])
        #expect(cards(setup).isEmpty)
    }

    @Test func aRemoteAgentsReadIsStillAskedAndATurnLeavesNoChangeCardOfItsOwn() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setPermission(.drafts)
        let agent = ScriptedACPAgent([
            [
                .permission(
                    title: "cat Garden.md", options: [allow, reject], kind: "execute",
                    rawInput: ["command": "cat Garden.md"])
            ]
        ])
        _ = setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Read it"
        setup.panel.send()
        #expect(await eventually { !cards(setup).isEmpty })
        setup.panel.answerPermission(try #require(cards(setup).first).id, option: "yes")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(agent.outcomes == ["permission:yes"])
        // The comparison with the local tree is for local agents: nothing here can be undone.
        #expect(setup.panel.entries.allSatisfy { if case .fileChange = $0.kind { false } else { true } })
    }

    @Test func aQuestionThatIsStillOpenWhenThePanelIsShutDownIsMarkedNotAnswered() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setPermission(.drafts)
        let agent = ScriptedACPAgent([
            [
                .permission(
                    title: "cat Garden.md", options: [allow, reject], kind: "execute",
                    rawInput: ["command": "cat Garden.md"])
            ]
        ])
        _ = setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Read it"
        setup.panel.send()
        #expect(await eventually { !cards(setup).isEmpty })
        #expect(cards(setup).first?.state == .pending)
        setup.panel.shutdown()
        #expect(cards(setup).first?.state == .cancelled)
        // A late answer does nothing.
        setup.panel.answerPermission(try #require(cards(setup).first).id, option: "yes")
        #expect(cards(setup).first?.state == .cancelled)
    }
}
