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

    @Test func aRemoteAgentsRequestsAlwaysShowACardWhateverTheAccessIs() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        // Full access is for local agents: a remote one is on the terms of its server, and the person answers.
        #expect(setup.settings.settings.permission == .full)
        let agent = ScriptedACPAgent([
            [.permission(title: "Edit Garden.md", options: [allow, reject], kind: "edit")]
        ])
        _ = setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Edit it"
        setup.panel.send()
        #expect(await eventually { !cards(setup).isEmpty })
        setup.panel.answerPermission(try #require(cards(setup).first).id, option: "no")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(agent.outcomes == ["permission:no"])
    }

    @Test func aRemoteAgentsReadIsStillAskedAndATurnLeavesNoChangeCardOfItsOwn() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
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
