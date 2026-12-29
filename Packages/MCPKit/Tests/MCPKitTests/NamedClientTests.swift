import Foundation
import Testing

@testable import MCPKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Programs with a token of their own (docs/08): they reach what the shared token reaches, one can be taken out alone,
/// and their name is in the audit log and in the version.
@Suite(.serialized, .timeLimit(.minutes(1))) struct NamedClientTests {
    private final class Local: @unchecked Sendable {
        let env: Env
        let server: LocalMCPServer
        let audit = MemoryAudit()
        let history = MemoryHistory()
        let port: UInt16
        let shared = MCPToken.generate()
        let raycast = MCPNamedClient(name: "Raycast", token: MCPToken.generate())
        let other = MCPNamedClient(name: "Other", token: MCPToken.generate())

        init() async throws {
            env = try await Env()
            server = LocalMCPServer(token: shared, port: 0)
            port = try server.start()
            server.setClients([raycast, other])
        }

        deinit { server.stop() }

        func serve(excluding folders: [String] = []) {
            var notes = env.configuration
            notes.excludedFolders = folders
            server.setVault(notes, writes: NoteWriteConfiguration(notes: notes, history: history, audit: audit))
        }

        struct Reply {
            var status: Int
            var session: String?
            var result: JSONValue?
        }

        func send(
            _ method: String, _ params: [String: JSONValue] = [:], token: String, session: String? = nil
        ) async throws -> Reply {
            var params = params
            if method != "initialize", session == nil { params["_meta"] = Env.modernMeta }
            let body: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": .object(params)]
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
            request.httpMethod = "POST"
            request.httpBody = body.serialized()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let session { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            return Reply(
                status: http?.statusCode ?? 0, session: http?.value(forHTTPHeaderField: "Mcp-Session-Id"),
                result: JSONValue.parse(data)?["result"])
        }

        func call(_ tool: String, _ arguments: [String: JSONValue], token: String) async throws -> JSONValue? {
            try await send("tools/call", ["name": .string(tool), "arguments": .object(arguments)], token: token).result
        }

        func open(_ token: String) async throws -> String? {
            let params: [String: JSONValue] = [
                "protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"],
            ]
            return try await send("initialize", params, token: token).session
        }
    }

    @Test func aClientIsKnownAlsoWhileNoVaultIsServed() async throws {
        let local = try await Local()
        #expect(try await local.send("tools/list", token: local.raycast.token).status == 503)
        #expect(try await local.send("tools/list", token: MCPToken.generate()).status == 401)
        local.serve()
        #expect(try await local.send("tools/list", token: local.raycast.token).status == 200)
        local.server.setVault(nil)
        #expect(try await local.send("tools/list", token: local.raycast.token).status == 503)
    }

    @Test func aClientGetsTheToolsAndTheRulesOfTheSharedToken() async throws {
        let local = try await Local()
        local.serve(excluding: ["Agent"])
        let shared = try await local.send("tools/list", token: local.shared).result
        #expect(shared != nil)
        #expect(try await local.send("tools/list", token: local.raycast.token).result == shared)
        let refused = try await local.call(
            "create_note", ["path": "Agent/New.md", "content": "x"], token: local.raycast.token)
        #expect(refused?["isError"]?.boolValue == true)
        #expect(!FileManager.default.fileExists(atPath: local.env.root.appendingPathComponent("Agent/New.md").path))
    }

    @Test func aRemovedClientIsRefusedAndTheOthersKeepTheirSessions() async throws {
        let local = try await Local()
        local.serve()
        let gone = try await local.open(local.raycast.token)
        let kept = try await local.open(local.other.token)
        #expect(gone != nil && kept != nil)
        // The session of one client is not a way in for another one.
        #expect(try await local.send("tools/list", token: local.other.token, session: gone).status == 404)

        local.server.setClients([local.other])
        #expect(try await local.send("tools/list", token: local.raycast.token, session: gone).status == 401)
        #expect(try await local.send("tools/list", token: local.raycast.token).status == 401)
        #expect(try await local.send("tools/list", token: local.other.token, session: kept).status == 200)
        #expect(try await local.send("tools/list", token: local.shared).status == 200)

        // The shared token can go without them.
        local.server.setToken(nil)
        #expect(try await local.send("tools/list", token: local.other.token, session: kept).status == 200)
    }

    /// Only the client that has it learns the names of the closed journals; a change counts for an open session too.
    @Test func thePermissionForJournalsIsOfOneClient() async throws {
        let journals = try await OverviewEnv()
        let raycast = MCPNamedClient(name: "Raycast", token: MCPToken.generate(), mayAddToJournals: true)
        let other = MCPNamedClient(name: "Other", token: MCPToken.generate())
        let shared = MCPToken.generate()
        let agent = MCPToken.generate()
        let local = try await Local()
        local.server.setToken(shared)
        local.server.setClients([raycast, other])
        let writes = NoteWriteConfiguration(
            notes: journals.configuration, history: local.history, audit: local.audit)
        local.server.setVault(journals.configuration, writes: writes)
        local.server.setScopedVault(token: agent, journals.configuration, writes: writes)

        func states(_ token: String) async throws -> Set<String> {
            let result = try await local.call("list_journals", [:], token: token)
            let items = result?["structuredContent"]?["items"]?.arrayValue ?? []
            return Set(items.compactMap { $0["state"]?.stringValue })
        }
        #expect(try await states(raycast.token) == ["open", "closed", "locked"])
        for token in [other.token, shared, agent] { #expect(try await states(token) == ["open"]) }

        let session = try await local.open(raycast.token)
        var without = raycast
        without.mayAddToJournals = false
        local.server.setClients([without, other])
        #expect(try await local.send("tools/list", token: raycast.token, session: session).status == 404)
        #expect(try await states(raycast.token) == ["open"])
        // Also after the vault is served again.
        local.server.setClients([raycast, other])
        local.server.setVault(journals.configuration)
        #expect(try await states(raycast.token) == ["open", "closed", "locked"])
        #expect(try await states(other.token) == ["open"])
    }

    @Test func aNewTokenOfAClientLocksOutTheOldOne() async throws {
        let local = try await Local()
        local.serve()
        let fresh = MCPNamedClient(name: "Raycast", token: MCPToken.generate())
        local.server.setClients([fresh, local.other])
        #expect(try await local.send("tools/list", token: local.raycast.token).status == 401)
        #expect(try await local.send("tools/list", token: fresh.token).status == 200)
    }

    @Test func theNameIsInTheAuditLogAndInTheVersion() async throws {
        let local = try await Local()
        local.serve()
        for (token, text) in [(local.shared, "one"), (local.raycast.token, "two"), (local.other.token, "three")] {
            let done = try await local.call(
                "append_to_note", ["path": "Client.md", "text": .string(text)], token: token)
            if done?["isError"]?.boolValue == true {
                _ = try await local.call("create_note", ["path": "Client.md", "content": "# Start\n"], token: token)
                _ = try await local.call("append_to_note", ["path": "Client.md", "text": .string(text)], token: token)
            }
        }
        #expect(local.history.clients == [nil, "Raycast", "Other"])
        let names = local.audit.entries.map(\.token)
        #expect(Set(names) == ["mcp-client", "Raycast", "Other"])
        // The log never has a token.
        #expect(!local.audit.entries.contains { "\($0)".contains("n62_") })

        // Every way of replacing a text keeps the name, and the list of versions shows it.
        _ = try await local.call("delete_note", ["path": "Client.md"], token: local.raycast.token)
        #expect(local.history.clients.last == "Raycast")
    }

    @Test func theListOfVersionsSaysWhichClientItWas() async throws {
        let local = try await Local()
        local.serve()
        _ = try await local.call(
            "create_note", ["path": "Client.md", "content": "# Start\n"], token: local.raycast.token)
        _ = try await local.call("append_to_note", ["path": "Client.md", "text": "a"], token: local.raycast.token)
        _ = try await local.call("append_to_note", ["path": "Client.md", "text": "b"], token: local.shared)
        let listed = try await local.call("list_versions", ["path": "Client.md"], token: local.shared)
        let items = listed?["structuredContent"]?["items"]?.arrayValue ?? []
        #expect(items.map { $0["client"]?.stringValue } == [nil, "Raycast"])
        #expect(items.allSatisfy { $0["reason"]?.stringValue == "replacedByAgent" })
    }
}
