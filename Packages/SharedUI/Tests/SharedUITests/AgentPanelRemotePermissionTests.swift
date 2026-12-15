import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// A remote agent's requests for permission are allowed at once, like those of a local one (docs/08, "Plná práva").
@MainActor @Suite struct AgentPanelRemotePermissionTests {
    private let allow = ScriptedACPAgent.Choice("yes", "Allow", "allow_once")
    private let reject = ScriptedACPAgent.Choice("no", "Reject", "reject_once")

    @Test func aRemoteAgentsRequestIsAllowedWithoutACard() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let agent = ScriptedACPAgent([
            [
                .permission(
                    title: "cat Garden.md", options: [reject, allow], kind: "execute",
                    rawInput: ["command": "cat Garden.md"])
            ]
        ])
        _ = setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Read it"))
        #expect(agent.outcomes == ["permission:yes"])
    }
}
