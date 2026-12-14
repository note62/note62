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
    @Test func readOnlyPrefersAModeThatDoesNotWrite() {
        let choice = ACPModePolicy.choose(
            intent: .readOnly,
            modes: modes(current: "default", ["default", "acceptEdits", "plan", "bypassPermissions"]))
        #expect(choice.switchTo == "plan")
        #expect(choice.result == nil)
    }

    @Test func aModeThatFitsAlreadyIsKept() {
        let read = ACPModePolicy.choose(intent: .readOnly, modes: modes(current: "read-only", ["read-only", "auto"]))
        #expect(read.switchTo == nil && read.result == nil)
        let ask = ACPModePolicy.choose(intent: .askBeforeChange, modes: modes(current: "default", ["default", "plan"]))
        #expect(ask.switchTo == nil && ask.result == nil)
    }

    @Test func askingLeavesEveryModeThatWritesWithoutAsking() {
        for risky in ["acceptEdits", "bypassPermissions", "yolo", "autoEdit", "auto", "full-access", "dontAsk"] {
            let choice = ACPModePolicy.choose(
                intent: .askBeforeChange, modes: modes(current: risky, [risky, "default", "plan"]))
            #expect(choice.switchTo == "default", "from \(risky)")
        }
    }

    @Test func theChoiceIsNotCaseSensitive() {
        let choice = ACPModePolicy.choose(intent: .readOnly, modes: modes(current: "Auto", ["Auto", "READ-ONLY"]))
        #expect(choice.switchTo == "READ-ONLY")
    }

    @Test func noKnownSafeModeMeansNotEnforced() {
        let none = ACPModePolicy.choose(intent: .readOnly, modes: modes(current: "default", ["default", "auto"]))
        #expect(none.switchTo == nil && none.result == .noSuitableMode)
        let risky = ACPModePolicy.choose(intent: .askBeforeChange, modes: modes(current: "yolo", ["yolo", "auto"]))
        #expect(risky.result == .noSuitableMode)
        #expect(ACPModePolicy.choose(intent: .readOnly, modes: nil).result == .noModes)
        #expect(ACPModePolicy.choose(intent: .readOnly, modes: modes(current: nil, [])).result == .noModes)
    }
}

@Suite("ACP session modes")
struct ACPSessionModesTests {
    @Test func theClientSwitchesTheAgentToTheStrictModeItAskedFor() async throws {
        let rig = try await ACPHarness.make(
            modes: modesJSON(current: "acceptEdits", ["default", "acceptEdits", "plan"]),
            other: { agent, method, id, _ in
                if method == "session/set_mode" { await agent.reply(id) }
            })
        let session = try await rig.openSession()
        let result = await rig.client.restrictMode(session: session, intent: .readOnly)
        #expect(result == .enforced(modeID: "plan"))
        let requests = await rig.agent.requests("session/set_mode")
        #expect(requests.count == 1)
        #expect(requests.first?["params"]?["modeId"]?.stringValue == "plan")
        #expect(requests.first?["params"]?["sessionId"]?.stringValue == session)
        #expect(await rig.client.modes(of: session)?.currentID == "plan")
        await rig.client.shutdown()
    }

    @Test func aModeThatFitsIsNotSetAgain() async throws {
        let rig = try await ACPHarness.make(modes: modesJSON(current: "default", ["default", "plan"]))
        let session = try await rig.openSession()
        let result = await rig.client.restrictMode(session: session, intent: .askBeforeChange)
        #expect(result == .enforced(modeID: "default"))
        #expect(await rig.agent.requests("session/set_mode").isEmpty)
        await rig.client.shutdown()
    }

    @Test func anAgentThatRefusesTheModeIsNotRestricted() async throws {
        let rig = try await ACPHarness.make(
            modes: modesJSON(current: "yolo", ["yolo", "default"]),
            other: { agent, method, id, _ in
                if method == "session/set_mode" { await agent.replyError(id, code: -32602, "no") }
            })
        let session = try await rig.openSession()
        let result = await rig.client.restrictMode(session: session, intent: .askBeforeChange)
        #expect(result == .notEnforced(.refused))
        await rig.client.shutdown()
    }

    @Test func anAgentWithoutModesIsNotRestricted() async throws {
        let rig = try await ACPHarness.make()
        let session = try await rig.openSession()
        let result = await rig.client.restrictMode(session: session, intent: .readOnly)
        #expect(result == .notEnforced(.noModes))
        #expect(await rig.agent.requests("session/set_mode").isEmpty)
        await rig.client.shutdown()
    }
}
