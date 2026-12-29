import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing

@testable import Note62dKit

private let mcpHeaders: HTTPFields = [.contentType: "application/json", .accept: "application/json, text/event-stream"]

private func post(
    _ client: any TestClientProtocol, _ message: ByteBuffer, secret: String?, headers extra: HTTPFields = [:]
) async throws -> TestResponse {
    var headers = mcpHeaders
    if let secret { headers[.authorization] = "Bearer \(secret)" }
    for field in extra { headers[field.name] = field.value }
    return try await client.execute(uri: "/mcp", method: .post, headers: headers, body: message) { $0 }
}

private func toolNames(_ response: TestResponse) -> [String] {
    json(response)?["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
}

struct HealthTests {
    @Test func reportsOkOnceTheVaultIsIndexed() async throws {
        let env = try await Env()
        try await env.run { client in
            try await client.execute(uri: "/healthz", method: .get) { response in
                #expect(response.status == .ok)
                #expect(json(response)?["status"] == "ok")
            }
        }
    }

    @Test func reportsStartingBeforeTheFirstIndexRun() async throws {
        let env = try await Env(ready: false)
        try await env.run { client in
            try await client.execute(uri: "/healthz", method: .get) { response in
                #expect(response.status == .serviceUnavailable)
                #expect(json(response)?["status"] == "starting")
            }
        }
    }

    @Test func refusesAFolderThatIsNotAVault() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("note62d-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: ConfigurationError.self) {
            try NoteServer(configuration: ServerConfiguration(vaultPath: folder.path), log: { _ in })
        }
    }
}

struct MCPAuthenticationTests {
    @Test func missingTokenIs401() async throws {
        let env = try await Env()
        try await env.run { client in
            let response = try await post(client, rpc("tools/list"), secret: nil)
            #expect(response.status == .unauthorized)
            #expect(response.headers[.wwwAuthenticate]?.hasPrefix("Bearer") == true)
        }
    }

    @Test func wrongTokenIs401() async throws {
        let env = try await Env()
        try await env.run { client in
            for secret in ["wrong", "", readSecret + "x", String(readSecret.dropLast()), feedSecret] {
                let response = try await post(client, rpc("tools/list"), secret: secret)
                #expect(response.status == .unauthorized, "secret '\(secret)'")
            }
        }
    }

    @Test func otherSchemesAndAQueryTokenAreRefused() async throws {
        let env = try await Env()
        try await env.run { client in
            let basic = try await post(
                client, rpc("tools/list"), secret: nil, headers: [.authorization: "Basic \(readSecret)"])
            #expect(basic.status == .unauthorized)
            let query = try await client.execute(
                uri: "/mcp?token=\(readSecret)", method: .post, headers: mcpHeaders, body: rpc("tools/list")
            ) { $0 }
            #expect(query.status == .unauthorized)
        }
    }

    @Test func schemeIsCaseInsensitive() async throws {
        let env = try await Env()
        try await env.run { client in
            let response = try await post(
                client, rpc("tools/list"), secret: nil, headers: [.authorization: "bearer \(readSecret)"])
            #expect(response.status == .ok)
        }
    }

    @Test func notReadyIs503AfterAuthentication() async throws {
        let env = try await Env(ready: false)
        try await env.run { client in
            #expect(try await post(client, rpc("tools/list"), secret: nil).status == .unauthorized)
            let response = try await post(client, rpc("tools/list"), secret: readSecret)
            #expect(response.status == .serviceUnavailable)
            #expect(response.headers[.retryAfter] != nil)
        }
    }

    @Test func foreignOriginIs403ButAConfiguredOneIsLetThrough() async throws {
        let env = try await Env { $0.allowedOrigins = ["https://notes.example.org"] }
        try await env.run { client in
            let foreign = try await post(
                client, rpc("tools/list"), secret: readSecret, headers: [.origin: "https://evil.example.com"])
            #expect(foreign.status == .forbidden)
            let allowed = try await post(
                client, rpc("tools/list"), secret: readSecret, headers: [.origin: "https://notes.example.org"])
            #expect(allowed.status == .ok)
        }
    }

    @Test func originRules() {
        #expect(originAllowed(origin: nil, host: "localhost:8062", allowed: []))
        #expect(originAllowed(origin: "http://localhost:8062", host: "localhost:8062", allowed: []))
        #expect(originAllowed(origin: "http://LOCALHOST:8062", host: "localhost:8062", allowed: []))
        #expect(!originAllowed(origin: "http://evil.example", host: "localhost:8062", allowed: []))
        #expect(!originAllowed(origin: "null", host: "localhost:8062", allowed: []))
        #expect(!originAllowed(origin: "http://localhost:8062", host: nil, allowed: []))
    }
}

struct MCPPermissionTests {
    @Test func aReadTokenSeesOnlyReadTools() async throws {
        let env = try await Env()
        try await env.run { client in
            let read = toolNames(try await post(client, rpc("tools/list"), secret: readSecret))
            #expect(
                read == [
                    "search_notes", "read_note", "list_notes", "get_backlinks", "list_tasks", "list_tags",
                    "get_outline", "list_recent_notes", "list_favorites", "count_tasks", "list_journals",
                    "get_daily_note", "list_habits", "get_habit",
                ])
            let write = toolNames(try await post(client, rpc("tools/list"), secret: writeSecret))
            #expect(
                write
                    == read + [
                        "create_note", "append_to_note", "edit_note", "add_task", "update_task", "move_note",
                        "delete_note", "delete_file", "archive_note", "list_trash", "restore_from_trash", "empty_trash",
                        "write_note", "insert_into_note", "set_properties", "add_tag", "remove_tag", "rename_tag",
                        "create_folder",
                        "delete_folder", "move_folder", "move_file", "write_attachment",
                        "list_versions", "read_version", "restore_version", "complete_task",
                        "capture", "add_journal_entry", "log_habit", "unlog_habit", "request_upload",
                    ])
        }
    }

    @Test func aReadTokenCannotCallAWriteTool() async throws {
        let env = try await Env()
        try await env.run { client in
            let arguments: JSONValue = ["path": "Nová poznámka.md", "content": "Text"]
            for tool in [
                "create_note", "append_to_note", "edit_note", "add_task", "update_task", "move_note", "delete_note",
                "delete_file", "archive_note", "list_trash", "restore_from_trash", "empty_trash",
                "write_note", "insert_into_note", "set_properties", "add_tag", "remove_tag", "rename_tag",
                "create_folder",
                "delete_folder", "move_folder", "move_file", "write_attachment",
                "list_versions", "read_version", "restore_version", "complete_task",
                "capture", "add_journal_entry", "log_habit", "unlog_habit",
            ] {
                let call = rpc("tools/call", ["name": .string(tool), "arguments": arguments])
                let refused = try await post(client, call, secret: readSecret)
                #expect(refused.status == .forbidden, "\(tool)")
                #expect(json(refused)?["error"]?["code"] == -32001)
                #expect(json(refused)?["id"] == 1)
            }
            // Nothing was written by the refused calls.
            #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Nová poznámka.md").path))
            let allowed = try await post(
                client, rpc("tools/call", ["name": "create_note", "arguments": arguments]), secret: writeSecret)
            #expect(allowed.status == .ok)
            #expect(json(allowed)?["result"]?["isError"] == false)
            #expect(FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Nová poznámka.md").path))
        }
    }

    @Test func aReadTokenAsksForTheDailyNoteButDoesNotCreateIt() async throws {
        let env = try await Env()
        try await env.run { client in
            func daily(_ arguments: JSONValue, _ secret: String) async throws -> JSONValue? {
                let call = rpc("tools/call", ["name": "get_daily_note", "arguments": arguments])
                return json(try await post(client, call, secret: secret))?["result"]
            }
            let asked = try await daily([:], readSecret)
            #expect(asked?["structuredContent"]?["exists"] == false)
            #expect(try await daily(["create": true], readSecret)?["isError"] == true)
            #expect(try await daily([:], writeSecret)?["structuredContent"]?["exists"] == false)
            let created = try await daily(["create": true], writeSecret)?["structuredContent"]
            #expect(created?["created"] == true && created?["link"] == nil)
        }
    }

    @Test func aReadTokenCanStillReadAndWriteTokensToo() async throws {
        let env = try await Env()
        try await env.run { client in
            for secret in [readSecret, writeSecret] {
                let call = rpc("tools/call", ["name": "search_notes", "arguments": ["query": "zlutoucky kun"]])
                let response = try await post(client, call, secret: secret)
                #expect(response.status == .ok)
                let items = json(response)?["result"]?["structuredContent"]?["items"]?.arrayValue ?? []
                #expect(items.contains { $0["path"] == "Ostatní.md" })
            }
        }
    }

    @Test func excludedFoldersStayHidden() async throws {
        let env = try await Env()
        try await env.run { client in
            let call = rpc("tools/call", ["name": "search_notes", "arguments": ["query": "Tajny"]])
            let response = try await post(client, call, secret: writeSecret)
            let items = json(response)?["result"]?["structuredContent"]?["items"]?.arrayValue ?? []
            #expect(items.isEmpty)
        }
    }
}

struct MCPTransportTests {
    @Test func aNotificationIs202WithoutABody() async throws {
        let env = try await Env()
        try await env.run { client in
            let message = ByteBuffer(string: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            let response = try await post(client, message, secret: readSecret)
            #expect(response.status == .accepted)
            #expect(response.body.readableBytes == 0)
        }
    }

    @Test func garbageGetsAJSONRPCError() async throws {
        let env = try await Env()
        try await env.run { client in
            let response = try await post(client, ByteBuffer(string: "not json"), secret: readSecret)
            #expect(response.status == .ok)
            #expect(json(response)?["error"]?["code"] == -32700)
        }
    }

    @Test func getIsNotAllowedButNeedsAToken() async throws {
        let env = try await Env()
        try await env.run { client in
            let anonymous = try await client.execute(uri: "/mcp", method: .get) { $0 }
            #expect(anonymous.status == .unauthorized)
            let response = try await client.execute(uri: "/mcp", method: .get, headers: bearer(readSecret)) { $0 }
            #expect(response.status == .methodNotAllowed)
            #expect(response.headers[.allow]?.contains("POST") == true)
        }
    }

    @Test func legacyClientsGetASessionAndOnlyItsTokenMayUseIt() async throws {
        let env = try await Env()
        try await env.run { client in
            let initialize = rpc(
                "initialize",
                [
                    "protocolVersion": "2025-11-25", "capabilities": [:],
                    "clientInfo": ["name": "test", "version": "1"],
                ], modern: false)
            let opened = try await post(client, initialize, secret: readSecret)
            #expect(opened.status == .ok)
            #expect(json(opened)?["result"]?["serverInfo"]?["name"] == "note62d")
            let sessionID = try #require(opened.headers[NoteServer.sessionHeader])
            let session: HTTPFields = [NoteServer.sessionHeader: sessionID]

            // The session remembers the handshake, so the call needs no per-request metadata.
            let listed = try await post(
                client, rpc("tools/list", modern: false), secret: readSecret, headers: session)
            #expect(toolNames(listed).contains("search_notes"))
            // A second connection may open its own session.
            let second = try await post(client, initialize, secret: readSecret)
            #expect(second.headers[NoteServer.sessionHeader] != sessionID)

            // Another token cannot use the session.
            let stolen = try await post(
                client, rpc("tools/list", modern: false), secret: writeSecret, headers: session)
            #expect(stolen.status == .notFound)
            let unknown = try await post(
                client, rpc("tools/list", modern: false), secret: readSecret,
                headers: [NoteServer.sessionHeader: "nope"])
            #expect(unknown.status == .notFound)

            let denied = try await client.execute(
                uri: "/mcp", method: .delete, headers: bearer(writeSecret) + session
            ) { $0 }
            #expect(denied.status == .notFound)
            let closed = try await client.execute(
                uri: "/mcp", method: .delete, headers: bearer(readSecret) + session
            ) { $0 }
            #expect(closed.status == .noContent)
            let after = try await post(
                client, rpc("tools/list", modern: false), secret: readSecret, headers: session)
            #expect(after.status == .notFound)
        }
    }

    @Test func aFailedHandshakeOpensNoSession() async throws {
        let env = try await Env()
        try await env.run { client in
            let response = try await post(client, rpc("initialize", [:], modern: false), secret: readSecret)
            #expect(response.status == .ok)
            #expect(json(response)?["error"] != nil)
            #expect(response.headers[NoteServer.sessionHeader] == nil)
        }
    }

    @Test func aWriteTokenSessionOffersTheWriteTools() async throws {
        let env = try await Env()
        try await env.run { client in
            let initialize = rpc(
                "initialize",
                ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]],
                modern: false)
            let opened = try await post(client, initialize, secret: writeSecret)
            let session: HTTPFields = [NoteServer.sessionHeader: try #require(opened.headers[NoteServer.sessionHeader])]
            let listed = try await post(client, rpc("tools/list", modern: false), secret: writeSecret, headers: session)
            #expect(toolNames(listed).contains("create_note"))
        }
    }
}

struct SessionPermissionTests {
    /// The tokens are read again while the server runs, so a client can lose a permission in the middle of a session.
    @Test func aSessionEndsWhenThePermissionOfItsTokenChanges() async throws {
        @Sendable func tool(_ answer: String, readOnly: Bool) -> MCPTool {
            MCPTool(
                name: "get_daily_note", title: "", description: "", inputSchema: ["type": "object"], readOnly: readOnly
            ) { _ in ToolOutput(["by": .string(answer)]) }
        }
        let endpoint = MCPEndpoint(
            tools: [tool("reading", readOnly: true)], writeTools: { _, _ in [tool("writing", readOnly: false)] },
            info: MCPServerInfo(name: "t", version: "0"), instructions: "", log: { _ in })
        func post(
            _ method: String, _ params: JSONValue, _ token: AccessToken, _ session: String?
        ) async -> MCPEndpoint.Reply {
            let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params]
            return await endpoint.post(body: message.serialized(), token: token, sessionID: session, address: "")
        }
        let hello: JSONValue = [
            "protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "c", "version": "1"],
        ]
        let call: JSONValue = ["name": "get_daily_note", "arguments": [:]]
        let writer = AccessToken(name: "a", secret: "", permission: .write)
        let session = try #require(await post("initialize", hello, writer, nil).sessionID)
        let written = await post("tools/call", call, writer, session)
        let answer = written.body.flatMap { JSONValue.parse($0) }
        #expect(answer?["result"]?["structuredContent"]?["by"] == "writing")

        let reader = AccessToken(name: "a", secret: "", permission: .read)
        let proposer = AccessToken(name: "a", secret: "", permission: .write, writeMode: .proposals)
        for token in [reader, proposer] {
            #expect(await post("tools/call", call, token, session).status == 404)
        }
    }
}

struct SessionStoreTests {
    @Test func idleSessionsExpireAndTheStoreIsBounded() async {
        let clock = Clock(Date(timeIntervalSince1970: 1000))
        let store = SessionStore(limit: 2, idleTimeout: 60, clock: { clock.now })
        let server = MCPServer(info: MCPServerInfo(name: "t", version: "0"), tools: [])
        await store.add("a", server: server, token: "t")
        clock.advance(10)
        await store.add("b", server: server, token: "t")
        clock.advance(10)
        await store.add("c", server: server, token: "t")
        #expect(await store.count == 2)
        #expect(await store.lookup("a", token: "t") == nil)
        #expect(await store.lookup("b", token: "t") != nil)
        clock.advance(120)
        #expect(await store.lookup("b", token: "t") == nil)
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) { self.date = date }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        date.addTimeInterval(seconds)
        lock.unlock()
    }
}

extension HTTPFields {
    static func + (lhs: HTTPFields, rhs: HTTPFields) -> HTTPFields {
        var result = lhs
        for field in rhs { result[field.name] = field.value }
        return result
    }
}
