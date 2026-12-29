import Foundation
import Testing

@testable import MCPKit

@Suite(.timeLimit(.minutes(1)))
struct ProtocolTests {
    let meta = Env.modernMeta

    private func initializeRequest(_ version: String, id: Int = 1) -> Data {
        line([
            "jsonrpc": "2.0", "id": .int(id), "method": "initialize",
            "params": [
                "protocolVersion": .string(version), "capabilities": [:],
                "clientInfo": ["name": "test", "version": "1"],
            ],
        ])
    }

    // MARK: Handshake (legacy era)

    @Test func initializeNegotiatesTheVersion() async throws {
        let server = stubServer()
        let response = parse(await server.handle(line: initializeRequest("2025-06-18")))
        #expect(response?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(response?["result"]?["serverInfo"]?["name"] == "stub")
        #expect(response?["result"]?["capabilities"]?["tools"] != nil)
        #expect(response?["id"] == 1)

        let other = stubServer()
        let unknown = parse(await other.handle(line: initializeRequest("1999-01-01")))
        #expect(unknown?["result"]?["protocolVersion"] == "2025-11-25")
    }

    @Test func legacyHandshakeThenTools() async throws {
        let server = stubServer()
        let before = parse(
            await server.handle(line: line(["jsonrpc": "2.0", "id": 5, "method": "tools/list"])))
        #expect(before?["error"]?["code"] == -32602)

        _ = await server.handle(line: initializeRequest("2025-11-25"))
        let initialized = await server.handle(
            line: line(["jsonrpc": "2.0", "method": "notifications/initialized"]))
        #expect(initialized == nil)  // a notification gets no response

        let list = parse(await server.handle(line: line(["jsonrpc": "2.0", "id": 6, "method": "tools/list"])))
        let tools = try #require(list?["result"]?["tools"]?.arrayValue)
        #expect(tools.count == 1)
        #expect(tools[0]["name"] == "stub")
        #expect(tools[0]["inputSchema"]?["type"] == "object")
        // The legacy result has no `resultType`.
        #expect(list?["result"]?["resultType"] == nil)

        let again = parse(await server.handle(line: initializeRequest("2025-11-25", id: 7)))
        #expect(again?["error"]?["code"] == -32600)
    }

    @Test func initializeNeedsParameters() async throws {
        let server = stubServer()
        let missing = parse(
            await server.handle(line: line(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]])))
        #expect(missing?["error"]?["code"] == -32602)
    }

    @Test func pingWorksAtAnyTime() async throws {
        let server = stubServer()
        let early = parse(await server.handle(line: line(["jsonrpc": "2.0", "id": "p", "method": "ping"])))
        #expect(early?["result"] == [:])
        #expect(early?["id"] == "p")
    }

    // MARK: Modern era

    @Test func modernRequestsNeedNoHandshake() async throws {
        let server = stubServer()
        let list = parse(
            await server.handle(
                line: line(["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": ["_meta": meta]])))
        #expect(list?["result"]?["resultType"] == "complete")
        #expect(list?["result"]?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "stub")
        #expect(list?["result"]?["tools"]?.arrayValue?.count == 1)
    }

    @Test func discoverDescribesTheServer() async throws {
        let server = stubServer()
        let response = parse(
            await server.handle(
                line: line(["jsonrpc": "2.0", "id": "d", "method": "server/discover", "params": ["_meta": meta]])))
        #expect(response?["result"]?["supportedVersions"] == ["2026-07-28"])
        #expect(response?["result"]?["capabilities"]?["tools"] != nil)
        #expect(response?["result"]?["resultType"] == "complete")
    }

    @Test func unsupportedModernVersionListsTheSupportedOnes() async throws {
        let server = stubServer()
        let response = parse(
            await server.handle(
                line: line([
                    "jsonrpc": "2.0", "id": 1, "method": "tools/list",
                    "params": [
                        "_meta": [
                            "io.modelcontextprotocol/protocolVersion": "2030-01-01",
                            "io.modelcontextprotocol/clientCapabilities": [:],
                        ]
                    ],
                ])))
        #expect(response?["error"]?["code"] == -32022)
        #expect(response?["error"]?["data"]?["supported"] == ["2026-07-28"])
        #expect(response?["error"]?["data"]?["requested"] == "2030-01-01")
    }

    @Test func modernRequestWithoutCapabilitiesIsMalformed() async throws {
        let server = stubServer()
        let response = parse(
            await server.handle(
                line: line([
                    "jsonrpc": "2.0", "id": 1, "method": "tools/list",
                    "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]],
                ])))
        #expect(response?["error"]?["code"] == -32602)
    }

    // MARK: Errors

    @Test func unknownMethod() async throws {
        let server = stubServer()
        let response = parse(
            await server.handle(
                line: line(["jsonrpc": "2.0", "id": 1, "method": "resources/list", "params": ["_meta": meta]])))
        #expect(response?["error"]?["code"] == -32601)
        #expect(response?["id"] == 1)
    }

    @Test func malformedMessages() async throws {
        let server = stubServer()
        let garbage = parse(await server.handle(line: Data("{not json".utf8)))
        #expect(garbage?["error"]?["code"] == -32700)
        #expect(garbage?["id"] == .null)

        let batch = parse(await server.handle(line: Data("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]".utf8)))
        #expect(batch?["error"]?["code"] == -32600)

        let notObject = parse(await server.handle(line: Data("42".utf8)))
        #expect(notObject?["error"]?["code"] == -32600)

        let wrongVersion = parse(await server.handle(line: line(["jsonrpc": "1.0", "id": 3, "method": "ping"])))
        #expect(wrongVersion?["error"]?["code"] == -32600)
        #expect(wrongVersion?["id"] == 3)

        let nullID = parse(await server.handle(line: line(["jsonrpc": "2.0", "id": nil, "method": "ping"])))
        #expect(nullID?["error"]?["code"] == -32600)

        let badParams = parse(
            await server.handle(line: line(["jsonrpc": "2.0", "id": 4, "method": "ping", "params": [1, 2]])))
        #expect(badParams?["error"]?["code"] == -32602)

        // A response from the client is ignored.
        let reply = await server.handle(line: line(["jsonrpc": "2.0", "id": 9, "result": [:]]))
        #expect(reply == nil)
    }

    @Test func toolsListRejectsAnUnknownCursor() async throws {
        let server = stubServer()
        let response = parse(
            await server.handle(
                line: line([
                    "jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": ["_meta": meta, "cursor": "x"],
                ])))
        #expect(response?["error"]?["code"] == -32602)
    }

    // MARK: tools/call

    private func call(_ server: MCPServer, _ params: [String: JSONValue]) async -> JSONValue? {
        var params = params
        params["_meta"] = meta
        return parse(
            await server.handle(
                line: line(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": .object(params)])))
    }

    @Test func callReturnsStructuredAndTextContent() async throws {
        let server = stubServer()
        let response = await call(server, ["name": "stub", "arguments": ["n": 1]])
        #expect(response?["result"]?["isError"] == false)
        #expect(response?["result"]?["structuredContent"] == ["ok": true])
        #expect(response?["result"]?["content"]?.arrayValue?.first?["text"] == "{\"ok\":true}")
    }

    @Test func callRejectsBadParameters() async throws {
        let server = stubServer()
        #expect(await call(server, [:])?["error"]?["code"] == -32602)
        #expect(await call(server, ["name": 3])?["error"]?["code"] == -32602)
        #expect(await call(server, ["name": "nope"])?["error"]?["code"] == -32602)
        #expect(await call(server, ["name": "stub", "arguments": [1]])?["error"]?["code"] == -32602)
        // No arguments at all is fine.
        #expect(await call(server, ["name": "stub"])?["result"]?["isError"] == false)
    }

    @Test func toolFailuresAreResultsNotProtocolErrors() async throws {
        let server = stubServer { arguments in
            if try arguments.int("n") == 1 { throw ToolError("n must not be 1") }
            struct Boom: Error {}
            throw Boom()
        }
        let failure = await call(server, ["name": "stub", "arguments": ["n": 1]])
        #expect(failure?["result"]?["isError"] == true)
        #expect(failure?["result"]?["content"]?.arrayValue?.first?["text"] == "n must not be 1")
        #expect(failure?["error"] == nil)

        let internalError = await call(server, ["name": "stub", "arguments": ["n": 2]])
        #expect(internalError?["result"]?["isError"] == true)
        #expect(
            internalError?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("Boom") == false)
    }

    @Test func oversizedResultIsReplacedByAnError() async throws {
        var limits = MCPLimits()
        limits.maxToolOutputBytes = 100
        let server = stubServer(limits: limits) { _ in ToolOutput(["text": .string(String(repeating: "x", count: 500))])
        }
        let response = await call(server, ["name": "stub"])
        #expect(response?["result"]?["isError"] == true)
        #expect(response?["result"]?["structuredContent"] == nil)
        #expect(
            response?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("larger than 100")
                == true)
    }

    @Test func fieldsOnlyForProgramsCountIntoTheSizeOfAResult() async throws {
        var limits = MCPLimits()
        limits.maxToolOutputBytes = 100
        let server = stubServer(limits: limits) { _ in
            var output = ToolOutput(["link": .string(String(repeating: "x", count: 500))])
            output.structuredOnly = ["link"]
            return output
        }
        let response = await call(server, ["name": "stub"])
        #expect(response?["result"]?["isError"] == true)
        #expect(response?["result"]?["structuredContent"] == nil)
    }

    // MARK: Cancellation

    @Test func cancelledRequestGetsNoResponse() async throws {
        let server = stubServer { _ in
            try await Task.sleep(for: .seconds(60))
            return ToolOutput(["late": true])
        }
        let request = line([
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": "stub", "_meta": meta],
        ])
        guard case .deferred(let task) = await server.accept(line: request) else {
            Issue.record("a tool call must be deferred")
            return
        }
        let cancel = await server.accept(
            line: line(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 7]]))
        guard case .none = cancel else {
            Issue.record("a notification gets no response")
            return
        }
        #expect(await task.value == nil)
        // The id is free again.
        let ping = await server.handle(
            line: line(["jsonrpc": "2.0", "id": 7, "method": "ping", "params": ["_meta": meta]]))
        #expect(ping != nil)
    }

    @Test func cancellingAnUnknownRequestIsIgnored() async throws {
        let server = stubServer()
        let result = await server.handle(
            line: line(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": "nope"]]))
        #expect(result == nil)
        let malformed = await server.handle(
            line: line(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": [:]]))
        #expect(malformed == nil)
    }

    @Test func aRunningRequestDoesNotBlockOthers() async throws {
        let server = stubServer { _ in
            try await Task.sleep(for: .seconds(60))
            return ToolOutput([:])
        }
        let slow = line([
            "jsonrpc": "2.0", "id": "slow", "method": "tools/call", "params": ["name": "stub", "_meta": meta],
        ])
        guard case .deferred(let task) = await server.accept(line: slow) else {
            Issue.record("expected a deferred request")
            return
        }
        let duplicate = parse(await server.handle(line: slow))
        #expect(duplicate?["error"]?["code"] == -32600)
        let ping = parse(await server.handle(line: line(["jsonrpc": "2.0", "id": 2, "method": "ping"])))
        #expect(ping?["result"] == [:])
        await server.cancelAll()
        #expect(await task.value == nil)
    }
}
