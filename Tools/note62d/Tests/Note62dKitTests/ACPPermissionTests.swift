import Foundation
import MCPKit
import Testing

@testable import Note62dKit

/// Who answers the permission requests of the agent (docs/08, "Zápis mimo Note62"): the server under full access, the
/// client under ask.
struct ACPPermissionTests {
    /// Runs `body` on a session opened with `access`.
    private func session(
        access: String, _ body: @escaping @Sendable (AgentLink) async throws -> Void
    ) async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(access: access)
                try await link.open()
                try await body(link)
            }
        }
        try await env.sessionsEnded()
    }

    @Test(.timeLimit(.minutes(1))) func fullAccessAnswersWithAllowAlwaysAndTheClientNeverSeesTheRequest() async throws {
        try await session(access: "full") { link in
            let answer = try await link.prompt("ask all")
            #expect(answer == "always")
            #expect(link.permissionRequests == 0)
        }
    }

    @Test(.timeLimit(.minutes(1))) func fullAccessAnswersWithAllowOnceWhenThatIsAllTheAgentOffers() async throws {
        try await session(access: "full") { link in
            let answer = try await link.prompt("ask once")
            #expect(answer == "once")
            #expect(link.permissionRequests == 0)
        }
    }

    @Test(.timeLimit(.minutes(1))) func fullAccessNeverAnswersAgainstWhatTheAgentOffered() async throws {
        try await session(access: "full") { link in
            // Only a refusal is offered: the person decides, the server does not answer.
            link.answersPermissionWith = "no"
            let answer = try await link.prompt("ask reject")
            #expect(answer == "no")
            #expect(link.permissionRequests == 1)
        }
    }

    @Test(.timeLimit(.minutes(1))) func anAgentThatStopsReadingBeforeTheAnswerEndsTheSession() async throws {
        // The server ignores SIGPIPE (main.swift), so a write to a closed pipe fails instead of ending the process.
        signal(SIGPIPE, SIG_IGN)
        try await session(access: "full") { link in
            // The answer cannot be written: the client is not left waiting for the turn, the connection ends.
            let turn = try await link.request(
                "session/prompt", #"{"sessionId":"s1","prompt":[{"type":"text","text":"askclosed"}]}"#)
            #expect(turn.result == nil)
            #expect(link.permissionRequests == 0)
        }
    }

    @Test(.timeLimit(.minutes(1))) func askPassesTheRequestToTheClientUnchanged() async throws {
        try await session(access: "ask") { link in
            link.answersPermissionWith = "once"
            let allowed = try await link.prompt("ask all")
            #expect(allowed == "once")
            link.answersPermissionWith = "no"
            let refused = try await link.prompt("ask all")
            #expect(refused == "no")
            #expect(link.permissionRequests == 2)
        }
    }

    @Test func theAnswerIsAJsonRpcResponseToTheRequest() throws {
        let relay = ACPRelay(workspace: "/work")
        func line(_ id: String, _ options: String) -> Data {
            Data(
                (#"{"jsonrpc":"2.0","id":\#(id),"method":"session/request_permission","params":{"options":[\#(options)]}}"#)
                    .utf8)
        }
        let always = #"{"kind":"allow_always","name":"A","optionId":"yes-always"}"#
        let once = #"{"kind":"allow_once","name":"O","optionId":"yes-once"}"#
        let reject = #"{"kind":"reject_always","name":"R","optionId":"no"}"#
        let both = try #require(relay.allowance(for: line("5", "\(once),\(always),\(reject)")))
        let value = try #require(JSONValue.parse(Data(both.utf8)))
        #expect(value["id"]?.intValue == 5)
        #expect(value["result"]?["outcome"]?["outcome"]?.stringValue == "selected")
        #expect(value["result"]?["outcome"]?["optionId"]?.stringValue == "yes-always")
        // A serializer that escapes `/` writes the same method.
        let escaped = Data(
            (#"{"jsonrpc":"2.0","id":6,"method":"session\/request_permission","params":{"options":[\#(once)]}}"#).utf8)
        #expect(try #require(relay.allowance(for: escaped)).contains("yes-once"))
        // The id keeps its type.
        let text = try #require(relay.allowance(for: line(#""abc""#, once)))
        #expect(JSONValue.parse(Data(text.utf8))?["id"]?.stringValue == "abc")
        // Nothing that allows, no id, another method, a response, a request that is too large: not answered.
        #expect(relay.allowance(for: line("5", reject)) == nil)
        #expect(relay.allowance(for: line("5", "")) == nil)
        let noID = Data(#"{"method":"session/request_permission","params":{"options":[]}}"#.utf8)
        #expect(relay.allowance(for: noID) == nil)
        #expect(relay.allowance(for: Data(#"{"id":1,"method":"fs/read_text_file","params":{}}"#.utf8)) == nil)
        #expect(relay.allowance(for: Data(#"{"id":1,"result":{"options":[]}}"#.utf8)) == nil)
        let big = String(repeating: "x", count: ACPRelay.largestRequest)
        let tooLarge = Data(
            (#"{"id":1,"method":"session/request_permission","params":{"note":"\#(big)","options":[\#(once)]}}"#).utf8)
        #expect(relay.allowance(for: tooLarge) == nil)
    }

    @Test func configureNeedsTheAccessAndIgnoresALevelOfAnEarlierProtocol() {
        #expect(ACPConfigure(#"{"event":"configure","access":"full"}"#)?.access == .full)
        #expect(ACPConfigure(#"{"event":"configure","access":"ask","permission":"write"}"#)?.access == .ask)
        #expect(ACPConfigure(#"{"event":"configure","permission":"write"}"#) == nil)
        #expect(ACPConfigure(#"{"event":"configure","access":"root"}"#) == nil)
    }
}
