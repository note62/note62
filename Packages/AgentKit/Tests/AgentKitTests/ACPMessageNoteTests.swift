import Foundation
import Testing
import VaultKit

@testable import AgentKit

/// What the client makes of message chunks by the protocol alone (outside a turn, another `messageId`), never by the
/// text. The agent is played in the test process.
@Suite("ACP messages outside the answer")
struct ACPMessageNoteTests {
    private static func chunk(_ text: String, messageID: String? = nil) -> JSONValue {
        var update: [String: JSONValue] = [
            "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": .string(text)],
        ]
        if let messageID { update["messageId"] = .string(messageID) }
        return .object(update)
    }

    @Test func aChunkOutsideATurnIsANoteAndOneInsideIsAnAnswer() async throws {
        let rig = try await ACPHarness.make { agent, method, id, params in
            guard method == "session/prompt" else { return }
            await agent.text(params["sessionId"]?.stringValue ?? "", "In")
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await rig.openSession()
        await rig.agent.update(session, Self.chunk("Before"))
        await eventually("the note") { await rig.log.updates().count == 1 }
        _ = try await rig.client.prompt(session: session, [.text("Hi")])
        await eventually("the answer") { await rig.log.updates().count == 2 }
        let expected: [ACPSessionUpdate] = [.agentNote(.text("Before")), .agentMessageChunk(.text("In"))]
        #expect(await rig.log.updates() == expected)
    }

    @Test func aChunkBeforeThePromptIsSentIsANote() async throws {
        let rig = try await ACPHarness.make { agent, method, id, params in
            guard method == "session/prompt" else { return }
            await agent.text(params["sessionId"]?.stringValue ?? "", "In")
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await rig.openSession()
        // The notes are read for the baseline and the prompt is not on its way yet: the turn has not started.
        let agent = rig.agent
        let log = rig.log
        await rig.client.setAfterCaptureHook {
            await agent.update(session, ACPMessageNoteTests.chunk("Early"))
            await eventually("the note") { await log.updates().count == 1 }
        }
        _ = try await rig.client.prompt(session: session, [.text("Hi")])
        await eventually("the answer") { await rig.log.updates().count == 2 }
        let expected: [ACPSessionUpdate] = [.agentNote(.text("Early")), .agentMessageChunk(.text("In"))]
        #expect(await rig.log.updates() == expected)
    }

    @Test func anotherMessageIDStartsANewMessage() async throws {
        let rig = try await ACPHarness.make { agent, method, id, params in
            guard method == "session/prompt" else { return }
            let session = params["sessionId"]?.stringValue ?? ""
            await agent.update(session, ACPMessageNoteTests.chunk("a", messageID: "m1"))
            await agent.update(session, ACPMessageNoteTests.chunk("b", messageID: "m1"))
            await agent.update(session, ACPMessageNoteTests.chunk("c", messageID: "m2"))
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await rig.openSession()
        _ = try await rig.client.prompt(session: session, [.text("Hi")])
        await eventually("all updates") { await rig.log.updates().count == 4 }
        let expected: [ACPSessionUpdate] = [
            .agentMessageChunk(.text("a")), .agentMessageChunk(.text("b")), .agentMessageBreak,
            .agentMessageChunk(.text("c")),
        ]
        #expect(await rig.log.updates() == expected)
    }
}
