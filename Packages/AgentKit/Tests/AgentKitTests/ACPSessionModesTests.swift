import Foundation
import Testing

@testable import AgentKit

private func modes(current: String?, _ ids: [String]) -> ACPSessionModes {
    ACPSessionModes(currentID: current, available: ids.map { ACPSessionModes.Mode(id: $0, name: $0) })
}

private func modesJSON(current: String, _ ids: [String]) -> JSONValue {
    [
        "currentModeId": .string(current),
        "availableModes": .array(ids.map { ["id": .string($0), "name": .string($0)] }),
    ]
}

@Suite("ACP mode policy")
struct ACPModePolicyTests {
    @Test func prefersTheModeThatWorksWithoutAsking() {
        let choice = ACPModePolicy.openMode(
            in: modes(current: "default", ["default", "acceptEdits", "plan", "bypassPermissions"]))
        #expect(choice == "bypassPermissions")
    }

    @Test func aModeThatWorksWithoutAskingIsKept() {
        #expect(ACPModePolicy.openMode(in: modes(current: "yolo", ["default", "yolo"])) == nil)
    }

    @Test func theChoiceIsNotCaseSensitive() {
        #expect(ACPModePolicy.openMode(in: modes(current: "default", ["default", "YOLO"])) == "YOLO")
    }

    @Test func noSuchModeMeansNoChange() {
        #expect(ACPModePolicy.openMode(in: modes(current: "default", ["default", "plan"])) == nil)
        #expect(ACPModePolicy.openMode(in: nil) == nil)
        #expect(ACPModePolicy.openMode(in: modes(current: nil, [])) == nil)
    }
}

@Suite("ACP session modes")
struct ACPSessionModesTests {
    @Test func theClientSwitchesTheAgentToTheModeThatDoesNotAsk() async throws {
        let rig = try await ACPHarness.make(
            modes: modesJSON(current: "default", ["default", "acceptEdits", "bypassPermissions"]),
            other: { agent, method, id, _ in
                if method == "session/set_mode" { await agent.reply(id) }
            })
        let session = try await rig.openSession()
        #expect(await rig.client.useOpenMode(session: session) == "bypassPermissions")
        let requests = await rig.agent.requests("session/set_mode")
        #expect(requests.count == 1)
        #expect(requests.first?["params"]?["modeId"]?.stringValue == "bypassPermissions")
        #expect(requests.first?["params"]?["sessionId"]?.stringValue == session)
        #expect(await rig.client.modes(of: session)?.currentID == "bypassPermissions")
        await rig.client.shutdown()
    }

    @Test func aModeThatFitsIsNotSetAgain() async throws {
        let rig = try await ACPHarness.make(modes: modesJSON(current: "yolo", ["default", "yolo"]))
        let session = try await rig.openSession()
        #expect(await rig.client.useOpenMode(session: session) == "yolo")
        #expect(await rig.agent.requests("session/set_mode").isEmpty)
        await rig.client.shutdown()
    }

    @Test func anAgentThatRefusesTheModeStaysInItsOwn() async throws {
        let rig = try await ACPHarness.make(
            modes: modesJSON(current: "default", ["default", "yolo"]),
            other: { agent, method, id, _ in
                if method == "session/set_mode" { await agent.replyError(id, code: -32602, "no") }
            })
        let session = try await rig.openSession()
        #expect(await rig.client.useOpenMode(session: session) == "default")
        await rig.client.shutdown()
    }

    @Test func anAgentWithoutModesIsLeftAlone() async throws {
        let rig = try await ACPHarness.make()
        let session = try await rig.openSession()
        #expect(await rig.client.useOpenMode(session: session) == nil)
        #expect(await rig.agent.requests("session/set_mode").isEmpty)
        await rig.client.shutdown()
    }
}
