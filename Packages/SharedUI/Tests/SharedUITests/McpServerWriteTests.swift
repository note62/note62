import EditorKit
import Foundation
import IndexKit
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

private typealias JSONValue = MCPKit.JSONValue

/// The write tools of the MCP server of the app (docs/08): over the live vault of a window, with the history and
/// the audit log outside the vault. Only temporary vaults, no agent and no model.
@MainActor
@Suite(.serialized) struct McpServerWriteTests {
    private let scratch = TestDefaults("note62-mcp-write-tests")
    private var defaults: UserDefaults { scratch.defaults }

    private func makeModel(support: TempFolder, writes: Bool = true) throws -> McpServerModel {
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        defaults.set(Int(port), forKey: McpServerModel.portKey)
        let model = McpServerModel(store: InMemoryMCPTokenStore(), defaults: defaults)
        model.supportDirectory = support.url
        model.writesAllowed = { _ in writes }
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

    private func call(
        _ model: McpServerModel, _ tool: String, _ arguments: [String: JSONValue], token: String? = nil
    ) async throws -> JSONValue? {
        try await rpc(
            model, "tools/call", ["name": .string(tool), "arguments": .object(arguments)], token: token)
    }

    private func toolNames(_ model: McpServerModel) async throws -> [String] {
        try await rpc(model, "tools/list")?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
    }

    @Test func aWriteGoesThroughTheLiveVaultKeepsTheHistoryAndLogsOutsideTheVault() async throws {
        let folder = try TempFolder()
        try folder.write("Zahrada.md", "# Zahrada\n\nTulipány na jaře.\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())

        #expect(try await toolNames(model).contains("edit_note"))
        let edited = try await call(
            model, "edit_note", ["path": "Zahrada.md", "old_text": "na jaře", "new_text": "v dubnu"])
        #expect(edited?["isError"] != true, "\(String(describing: edited))")
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Zahrada.md"), encoding: .utf8).contains("v dubnu")
        )

        // The earlier text is in the version history of the vault, and the log is there too; both outside the vault.
        let root = VaultSupportFolders.root(applicationSupport: support.url, vaultID: session.vault.id)
        let history = StoredVersionHistory(
            storage: FileVersionHistoryStorage(
                directory: VaultSupportFolders.history(applicationSupport: support.url, vaultID: session.vault.id)),
            deviceName: "test")
        let versions = try await history.versions(of: "Zahrada.md")
        #expect(versions.count == 1 && versions[0].reason == .replacedByAgent)
        let audit = try String(contentsOf: root.appendingPathComponent("mcp-audit.log"), encoding: .utf8)
        #expect(audit.contains("edit_note") && !audit.contains("Tulipány"))
        let inVault = FileManager.default.enumerator(atPath: folder.url.path)?.allObjects as? [String] ?? []
        #expect(!inVault.contains { $0.contains("mcp-audit") || $0.contains("history") })

        // Deleting goes to the trash of the vault.
        let deleted = try await call(model, "delete_note", ["path": "Zahrada.md"])
        #expect(deleted?["isError"] != true)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Zahrada.md").path))
        session.stop()
    }

    @Test func withWritingSwitchedOffTheServerOnlyReads() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support, writes: false)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())

        let names = try await toolNames(model)
        #expect(names.contains("read_note") && !names.contains("create_note") && !names.contains("delete_note"))
        let refused = try await call(model, "create_note", ["path": "B.md", "content": "x"])
        #expect(refused == nil || refused?["isError"] == true)  // an unknown tool is a protocol error
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("B.md").path))
        let text = try await rpc(model, "server/discover")?["instructions"]?.stringValue ?? ""
        #expect(text.contains("only reads") && !text.contains("create_note"))
        session.stop()
    }

    @Test func foldersExcludedFromAgentsCannotBeWrittenTo() async throws {
        let folder = try TempFolder()
        try folder.write("Soukrome/Denik.md", "# Deník\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.excludedFolders = { _ in ["Soukrome"] }
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        let created = try await call(model, "create_note", ["path": "Soukrome/Nova.md", "content": "x"])
        #expect(created?["isError"] == true)
        let appended = try await call(model, "append_to_note", ["path": "Soukrome/Denik.md", "content": "x"])
        #expect(appended?["isError"] == true)
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Soukrome/Denik.md"), encoding: .utf8)
                == "# Deník\n")
        session.stop()
    }

    @Test func theRulesOfTheVaultReachTheAgent() async throws {
        let folder = try TempFolder()
        try folder.write("AGENTS.md", "Piš česky.\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        let text = try await rpc(model, "server/discover")?["instructions"]?.stringValue ?? ""
        #expect(text.contains("Piš česky."))
        let tool = try await call(model, "get_vault_instructions", [:])
        #expect(tool?["structuredContent"]?["text"]?.stringValue == "Piš česky.\n")
        session.stop()
    }

    /// What the agent writes comes to the editor like a change from outside: the text typed meanwhile is kept.
    @Test func aWriteWhileTheNoteIsBeingTypedInIsMergedNotLost() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "l1\nl2\nl3\nl4\nl5\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())

        let note = OpenNote(
            vault: session.vault, path: "A.md", text: try session.vault.readNote(at: "A.md"),
            autosaveDelay: .seconds(3600))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.text = "l1\nl2\nl3?\nl4\nl5\n"  // typed, not saved yet
        buffer.type("", in: note)

        let edited = try await call(model, "edit_note", ["path": "A.md", "old_text": "l1", "new_text": "L1"])
        #expect(edited?["isError"] != true, "\(String(describing: edited))")
        note.diskDidChange(try session.vault.readNote(at: "A.md"))
        #expect(note.conflict == nil)
        // The app gives the rewritten note its stable ID (docs/02).
        #expect(buffer.text == withID("L1\nl2\nl3?\nl4\nl5\n"))
        session.stop()
    }

    @Test func theSettingIsOnUnlessTheUserSwitchedItOff() throws {
        #expect(AgentSettings().allowsMCPWrites)
        let old = try JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8))
        #expect(old.allowsMCPWrites)
        var off = AgentSettings()
        off.allowsMCPWrites = false
        let stored = try JSONDecoder().decode(AgentSettings.self, from: try JSONEncoder().encode(off))
        #expect(!stored.allowsMCPWrites)
    }
}
