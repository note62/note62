import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("ACP session/load")
struct ACPLoadSessionTests {
    /// An agent that replays the conversation before it answers `session/load`, as the protocol says.
    private func replaying(_ id: String = "old-1") -> FakeAgent.Handler {
        { agent, method, rpc, params in
            guard method == "session/load" else { return }
            await agent.text(params["sessionId"]?.stringValue ?? id, "replayed answer")
            await agent.update(
                id, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "replayed question"]])
            await agent.reply(rpc, .null)
        }
    }

    @Test func loadsASessionTheAgentKeptAndDropsTheReplay() async throws {
        let rig = try await ACPHarness.make(loadSession: true, other: replaying())
        let result = try await rig.client.initialize()
        #expect(result.capabilities.loadSession)
        try await rig.client.loadSession("old-1", mcpServers: [.stdio(name: "note62", command: "/bin/mcp")])

        let request = try #require(await rig.agent.requests("session/load").first?["params"])
        #expect(request["sessionId"]?.stringValue == "old-1")
        #expect(request["cwd"]?.stringValue == rig.env.vault.rootURL.standardizedFileURL.path)
        #expect(request["mcpServers"]?.arrayValue?.count == 1)
        // The panel already has the conversation: what the agent replays never reaches it.
        #expect(await rig.log.updates().isEmpty)

        // The session is usable: the next update of it is delivered.
        await rig.agent.text("old-1", "a new answer")
        await eventually("the update after the load") { await rig.log.updates().count == 1 }
        await rig.client.shutdown()
    }

    @Test func anAgentWithoutTheCapabilityIsNotAsked() async throws {
        let rig = try await ACPHarness.make(loadSession: false)
        _ = try await rig.client.initialize()
        await #expect(throws: ACPError.unsupported("session/load")) { try await rig.client.loadSession("old-1") }
        #expect(await rig.agent.requests("session/load").isEmpty)
        await rig.client.shutdown()
    }

    @Test func aSessionTheAgentDoesNotKnowIsAnErrorAndLeavesNoSession() async throws {
        let rig = try await ACPHarness.make(loadSession: true) { agent, method, rpc, _ in
            if method == "session/load" { await agent.replyError(rpc, code: -32002, "Session not found") }
        }
        _ = try await rig.client.initialize()
        await #expect(throws: ACPError.rpc(code: -32002, message: "Session not found")) {
            try await rig.client.loadSession("gone")
        }
        // The id is free again: a prompt to it is refused, not played.
        await #expect(throws: ACPError.unknownSession("gone")) {
            try await rig.client.prompt(session: "gone", [.text("hi")])
        }
        await rig.client.shutdown()
    }

    @Test func loadingNeedsInitialize() async throws {
        let rig = try await ACPHarness.make(loadSession: true)
        await #expect(throws: ACPError.notInitialized) { try await rig.client.loadSession("x") }
    }

    @Test func notesTheAgentReadsAreReported() async throws {
        let rig = try await ACPHarness.make(
            files: ["Plan.md": "one\n", "Personal/Diary.md": "p\n"], excluded: ["Personal"])
        _ = try await rig.openSession()
        _ = await rig.agent.call("fs/read_text_file", ["sessionId": "sess-1", "path": .string(rig.path("Plan.md"))])
        // A note the agent may not read is not in the conversation.
        _ = await rig.agent.call(
            "fs/read_text_file", ["sessionId": "sess-1", "path": .string(rig.path("Personal/Diary.md"))])
        await eventually("the read event") { await rig.log.noteReads() == ["Plan.md"] }
        #expect(await rig.log.noteReads() == ["Plan.md"])
        await rig.client.shutdown()
    }

    @Test func aLoadedSessionKeepsItsModesAndIsPutIntoTheOpenOne() async throws {
        let rig = try await ACPHarness.make(loadSession: true) { agent, method, rpc, params in
            if method == "session/load" {
                let id = params["sessionId"]?.stringValue ?? "old-1"
                // The mode changes during the replay: the answer still names the one before.
                await agent.update(id, ["sessionUpdate": "current_mode_update", "currentModeId": "acceptEdits"])
                await agent.reply(
                    rpc,
                    [
                        "modes": [
                            "currentModeId": "default",
                            "availableModes": [
                                ["id": "default", "name": "default"], ["id": "acceptEdits", "name": "x"],
                                ["id": "bypassPermissions", "name": "y"],
                            ],
                        ]
                    ])
            } else if method == "session/set_mode" {
                await agent.reply(rpc, [:])
            }
        }
        _ = try await rig.client.initialize()
        try await rig.client.loadSession("old-1")
        #expect(await rig.client.modes(of: "old-1")?.currentID == "acceptEdits")
        #expect(await rig.client.useOpenMode(session: "old-1") == "bypassPermissions")
        let sent = await rig.agent.requests("session/set_mode").first?["params"]
        #expect(sent?["modeId"]?.stringValue == "bypassPermissions")
        await rig.client.shutdown()
    }
}
