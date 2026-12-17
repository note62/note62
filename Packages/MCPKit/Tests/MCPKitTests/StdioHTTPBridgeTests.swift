import Foundation
import Testing

@testable import MCPKit

/// The bridge of an agent over stdio to the MCP server over HTTP, with a transport that records the requests.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [BridgeRequest] = []
    var requests: [BridgeRequest] { lock.withLock { recorded } }

    func record(_ request: BridgeRequest) { lock.withLock { recorded.append(request) } }
}

@Suite struct StdioHTTPBridgeTests {
    private func json(_ text: String) -> BridgeResponse {
        BridgeResponse(status: 200, headers: ["content-type": "application/json"], body: Data(text.utf8))
    }

    @Test func aReplyGoesBackAsOneLine() async throws {
        let bridge = StdioHTTPBridge { _ in self.json(#"{"jsonrpc":"2.0","id":1,"result":{"tools":[]}}"#) }
        let line = try #require(await bridge.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        #expect(!line.contains("\n"))
        #expect(JSONValue.parse(Data(line.utf8))?["result"]?["tools"]?.arrayValue?.isEmpty == true)
    }

    @Test func aNotificationGetsNoReply() async {
        let bridge = StdioHTTPBridge { _ in BridgeResponse(status: 202) }
        let reply = await bridge.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(reply == nil)
    }

    @Test func theSessionAndTheVersionOfInitializeAreSentWithTheNextRequests() async throws {
        let recorder = Recorder()
        let bridge = StdioHTTPBridge { request in
            recorder.record(request)
            if JSONValue.parse(request.body)?["method"]?.stringValue == "initialize" {
                return BridgeResponse(
                    status: 200, headers: ["mcp-session-id": "abc"],
                    body: Data(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25"}}"#.utf8))
            }
            return BridgeResponse(status: 202)
        }
        _ = await bridge.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        _ = await bridge.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let requests = recorder.requests
        #expect(requests.count == 2)
        #expect(requests[0].headers["Mcp-Session-Id"] == nil)
        #expect(requests[1].headers["Mcp-Session-Id"] == "abc")
        #expect(requests[1].headers["MCP-Protocol-Version"] == "2025-11-25")
    }

    @Test func aRefusedRequestBecomesAnErrorTheAgentCanRead() async throws {
        let bridge = StdioHTTPBridge { _ in BridgeResponse(status: 401) }
        let line = try #require(await bridge.handle(line: #"{"jsonrpc":"2.0","id":"x","method":"tools/list"}"#))
        let reply = try #require(JSONValue.parse(Data(line.utf8)))
        #expect(reply["id"]?.stringValue == "x")
        #expect(reply["error"]?["message"]?.stringValue?.contains("401") == true)
        // A notification that fails has nobody waiting: no reply.
        #expect(await bridge.handle(line: #"{"jsonrpc":"2.0","method":"notifications/cancelled"}"#) == nil)
    }

    @Test func anUnreachableServerBecomesAnError() async throws {
        let bridge = StdioHTTPBridge { _ in throw URLError(.cannotConnectToHost) }
        let line = try #require(await bridge.handle(line: #"{"jsonrpc":"2.0","id":7,"method":"tools/list"}"#))
        #expect(JSONValue.parse(Data(line.utf8))?["error"]?["code"]?.intValue == -32000)
    }

    @Test func aMessageThatIsNotJSONGetsAParseError() async throws {
        let bridge = StdioHTTPBridge { _ in BridgeResponse(status: 202) }
        let line = try #require(await bridge.handle(line: "not json"))
        let reply = try #require(JSONValue.parse(Data(line.utf8)))
        #expect(reply["id"] == .null)
        #expect(reply["error"]?["code"]?.intValue == -32700)
    }
}
