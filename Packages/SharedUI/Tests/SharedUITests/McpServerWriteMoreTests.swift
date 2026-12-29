import AgentKit
import Foundation
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

private typealias JSONValue = MCPKit.JSONValue

/// The switch for writing while the server runs, the tokens of the agents, a move and the shared history.
@MainActor
@Suite(.serialized) struct McpServerWriteMoreTests {
    private let scratch = TestDefaults("note62-mcp-write-more")
    private var defaults: UserDefaults { scratch.defaults }

    private func makeModel(support: TempFolder) throws -> McpServerModel {
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        defaults.set(Int(port), forKey: McpServerModel.portKey)
        let model = McpServerModel(store: InMemoryMCPTokenStore(), defaults: defaults)
        model.supportDirectory = support.url
        return model
    }

    private func rpc(
        _ model: McpServerModel, _ method: String, _ params: [String: JSONValue] = [:], token: String? = nil
    ) async throws -> JSONValue? {
        let url = try #require(model.serverDescription?.url)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        var params = params
        params["_meta"] = [
            "io.modelcontextprotocol/protocolVersion": "2026-07-28",
            "io.modelcontextprotocol/clientCapabilities": [:],
        ]
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": .object(params)]
        request.httpBody = message.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(try #require(token ?? model.token))", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        return JSONValue.parse(data)?["result"]
    }

    private func toolNames(_ model: McpServerModel, token: String? = nil) async throws -> [String] {
        try await rpc(model, "tools/list", token: token)?["tools"]?.arrayValue?.compactMap {
            $0["name"]?.stringValue
        } ?? []
    }

    @Test func theSwitchReachesTheRunningServerForTheSharedTokenAndTheAgents() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        let model = try makeModel(support: support)
        model.follow(settings)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        var http = ACPAgentCapabilities()
        http.mcpHTTP = true
        let servers = model.acpServers(for: session, capabilities: http)
        guard case .http(_, _, let headers)? = servers.first,
            let agentToken = headers["Authorization"]?.replacingOccurrences(of: "Bearer ", with: "")
        else {
            Issue.record("the agent got no server")
            return
        }

        // On by default: both tokens write.
        #expect(try await toolNames(model).contains("create_note"))
        #expect(try await toolNames(model, token: agentToken).contains("create_note"))
        let created = try await rpc(
            model, "tools/call", ["name": "create_note", "arguments": ["path": "Agent/Nova.md", "content": "x\n"]],
            token: agentToken)
        #expect(created?["isError"] != true, "\(String(describing: created))")
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Agent/Nova.md").path))

        // Switched off for this vault: the running server only reads, for both of them.
        settings.setMCPWrites(false, for: session.vault.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!(try await toolNames(model)).contains("create_note"))
        #expect(!(try await toolNames(model, token: agentToken)).contains("create_note"))
        let text = try await rpc(model, "server/discover")?["instructions"]?.stringValue ?? ""
        #expect(text.contains("only reads"))

        settings.setMCPWrites(true, for: session.vault.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await toolNames(model).contains("create_note"))
        session.stop()
    }

    @Test func aMoveTellsTheIndexOfTheWindow() async throws {
        let folder = try TempFolder()
        try folder.write("Zahrada.md", "# Zahrada\n\nViz [[Kompost]].\n")
        try folder.write("Kompost.md", "# Kompost\n\nBiodpad a žížaly.\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        let moved = try await rpc(
            model, "tools/call",
            ["name": "move_note", "arguments": ["from": "Kompost.md", "to": "Zahrada/Kompost.md"]])
        #expect(moved?["isError"] != true, "\(String(describing: moved))")
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Zahrada/Kompost.md").path))
        let found = try await rpc(
            model, "tools/call", ["name": "search_notes", "arguments": ["query": "zizaly"]])
        let paths = found?["structuredContent"]?["items"]?.arrayValue?.compactMap { $0["path"]?.stringValue }
        #expect(paths == ["Zahrada/Kompost.md"])
        session.stop()
    }

    @Test func aProgramCapturesAddsAnEntryAndGetsTheFavoritesInTheChosenOrder() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        try folder.write("B.md", "b\n")
        try folder.write("A.md", "a\n")
        try FavoritesStore(vault: session.vault).write(FavoritesList(paths: ["B.md", "A.md"]))
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        func call(_ tool: String, _ arguments: JSONValue) async throws -> JSONValue? {
            try await rpc(model, "tools/call", ["name": .string(tool), "arguments": arguments])
        }

        let captured = try await call("capture", ["text": "Milk"])?["structuredContent"]
        #expect(captured?["path"]?.stringValue == session.captureDeskPath)
        #expect(session.vault.loadQuickNote() == session.captureDeskPath)

        let journals = try await call("list_journals", [:])?["structuredContent"]?["items"]?.arrayValue ?? []
        #expect(journals.map { $0["name"]?.stringValue } == ["Diary"], "the switch of the other one is off")
        let id = try #require(journals.first?["id"])
        let entry = try await call("add_journal_entry", ["journal": id, "text": "Lake", "date": "2026-12-29"])
        #expect(entry?["structuredContent"]?["path"]?.stringValue == "Diary/2026-12-29 2.md")
        #expect(entry?["structuredContent"]?["link"] != nil)
        let hidden = JSONValue.string(JournalStore.identifier(for: "Other"))
        #expect(try await call("add_journal_entry", ["journal": hidden, "text": "x"])?["isError"] == true)

        func favorites() async throws -> [String?] {
            let items = try await call("list_favorites", [:])?["structuredContent"]?["items"]?.arrayValue ?? []
            return items.map { $0["name"]?.stringValue }
        }
        #expect(try await favorites() == ["B", "A"])
        defaults.set(FavoriteOrder.name.rawValue, forKey: VaultSession.favoritesSortKey)
        #expect(try await favorites() == ["A", "B"])
    }

    @Test func theHistoryOfAVaultIsOneInstanceForTheSynchronizationAndTheAgent() async throws {
        let support = try TempFolder()
        let directory = support.url.appendingPathComponent("history")
        let first = SharedVersionHistories.history(directory: directory, deviceName: "a")
        let again = SharedVersionHistories.history(directory: directory, deviceName: "b")
        #expect(first === again)
        // A version of the agent survives what the synchronization keeps afterwards.
        let agent = AgentVaultHistory(directory: directory)
        let id = try await agent.preserve(path: "A.md", data: Data("agent".utf8), tool: "edit_note", protecting: [])
        try await first.preserve(path: "B.md", data: Data("sync".utf8), reason: .replacedByRemote)
        let versions = try await again.versions(of: "A.md")
        #expect(versions.map(\.id) == [id].compactMap { $0 })
        #expect(try await again.versions(of: "B.md").count == 1)
        let other = SharedVersionHistories.history(
            directory: support.url.appendingPathComponent("other"), deviceName: "a")
        #expect(other !== first)
    }
}
