import Foundation
import Testing
import VaultKit

@testable import MCPKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The local HTTP server of the app with and without the write tools, and the rules of the vault (`AGENTS.md`).
private final class WritableLocal: @unchecked Sendable {
    let env: Env
    let server: LocalMCPServer
    let audit = MemoryAudit()
    let history = MemoryHistory()
    let token = MCPToken.generate()
    let port: UInt16

    init(writes: Bool, prepare: (URL) throws -> Void = { _ in }) async throws {
        env = try await Env(prepare: prepare)
        server = LocalMCPServer(token: token, port: 0)
        port = try server.start()
        server.setVault(env.configuration, writes: writes ? makeWrites() : nil)
    }

    deinit { server.stop() }

    func makeWrites() -> NoteWriteConfiguration {
        NoteWriteConfiguration(notes: env.configuration, history: history, audit: audit)
    }

    func rpc(_ method: String, _ params: [String: JSONValue] = [:]) async throws -> JSONValue? {
        var params = params
        params["_meta"] = Env.modernMeta
        let body: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": .object(params)]
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = body.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        return JSONValue.parse(data)?["result"]
    }

    func instructions() async throws -> String {
        try await rpc("server/discover")?["instructions"]?.stringValue ?? ""
    }

    func toolNames() async throws -> [String] {
        try await rpc("tools/list")?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async throws -> ToolResult {
        let result = try await rpc("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
        return ToolResult(
            isError: result?["isError"]?.boolValue ?? true,
            text: result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "",
            data: result?["structuredContent"])
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct LocalServerWriteTests {
    private static let writeTools = [
        "create_note", "append_to_note", "edit_note", "add_task", "update_task", "move_note", "delete_note",
        "delete_file", "archive_note", "list_trash", "restore_from_trash", "empty_trash",
        "write_note", "insert_into_note", "set_properties", "list_versions", "read_version", "restore_version",
        "complete_task", "log_habit", "unlog_habit", "capture", "add_journal_entry",
    ]

    @Test func withoutWritesTheServerOnlyReads() async throws {
        let local = try await WritableLocal(writes: false)
        let names = try await local.toolNames()
        #expect(Set(names).isDisjoint(with: Self.writeTools))
        #expect(names.contains("get_vault_instructions"))
        let text = try await local.instructions()
        #expect(text.contains("only reads"))
        #expect(!text.contains("create_note"))
        let refused = try await local.call("create_note", ["path": "Nova.md", "content": "x"])
        #expect(refused.isError)
        #expect(
            !local.env.root.appendingPathComponent("Nova.md").isFileURL
                || !FileManager.default.fileExists(
                    atPath: local.env.root.appendingPathComponent("Nova.md").path)
        )
    }

    @Test func withWritesTheToolsAreOfferedAndTheInstructionsDoNotSayReadOnly() async throws {
        let local = try await WritableLocal(writes: true)
        let names = try await local.toolNames()
        #expect(Self.writeTools.allSatisfy(names.contains))
        let text = try await local.instructions()
        #expect(text.contains("create_note"))
        #expect(!text.lowercased().contains("read-only"))
        #expect(!text.contains("only reads"))
    }

    @Test func aWriteKeepsTheHistoryAndTheAuditAndGoesToTheLiveVault() async throws {
        let local = try await WritableLocal(writes: true)
        let created = try await local.call("create_note", ["path": "Agent/Nova.md", "content": "# Nová\n\nText\n"])
        #expect(!created.isError, "\(created.text)")
        let url = local.env.root.appendingPathComponent("Agent/Nova.md")
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Nová\n\nText\n")

        let edited = try await local.call(
            "edit_note", ["path": "Agent/Nova.md", "old_text": "Text", "new_text": "Změněno"])
        #expect(!edited.isError, "\(edited.text)")
        #expect(try String(contentsOf: url, encoding: .utf8).contains("Změněno"))
        #expect(local.history.versions.map(\.path) == ["Agent/Nova.md"])
        #expect(String(bytes: local.history.versions[0].data, encoding: .utf8)?.contains("Text") == true)

        let deleted = try await local.call("delete_note", ["path": "Agent/Nova.md"])
        #expect(!deleted.isError, "\(deleted.text)")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(local.audit.entries.map(\.tool) == ["create_note", "edit_note", "delete_note"])
        #expect(local.audit.entries.allSatisfy { $0.token == "mcp-client" })
    }

    @Test func protectedAndLockedPlacesStayOutOfReach() async throws {
        let local = try await WritableLocal(writes: true)
        for path in [".note62/x.md", "../Utek.md", "/abs.md"] {
            let result = try await local.call("create_note", ["path": .string(path), "content": "x"])
            #expect(result.isError, "\(path)")
        }
        #expect(!FileManager.default.fileExists(atPath: local.env.root.appendingPathComponent(".note62/x.md").path))
    }

    // MARK: AGENTS.md

    @Test func theRulesOfTheVaultAreTheInstructionsAndATool() async throws {
        let local = try await WritableLocal(
            writes: true,
            prepare: { root in
                try Data("Piš česky.\nNic nemaž.\n".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
            })
        let text = try await local.instructions()
        #expect(text.contains("Piš česky."))
        #expect(text.contains("create_note"))  // the rules come after what the server says about itself
        let tool = try await local.call("get_vault_instructions")
        #expect(!tool.isError)
        #expect(tool.data?["found"]?.boolValue == true)
        #expect(tool.data?["text"]?.stringValue == "Piš česky.\nNic nemaž.\n")
        #expect(tool.data?["truncated"]?.boolValue == false)
    }

    @Test func aMissingFileIsNoProblem() async throws {
        let local = try await WritableLocal(writes: true)
        let text = try await local.instructions()
        #expect(!text.contains("Rules of this vault"))
        let tool = try await local.call("get_vault_instructions")
        #expect(!tool.isError)
        #expect(tool.data?["found"]?.boolValue == false)
    }

    @Test func longRulesAreCutInTheInstructionsButWholeInTheTool() async throws {
        let long = String(repeating: "Pravidlo číslo jedna.\n", count: 1_000)  // 22 000 characters
        let local = try await WritableLocal(
            writes: false,
            prepare: { root in try Data(long.utf8).write(to: root.appendingPathComponent("AGENTS.md")) })
        let text = try await local.instructions()
        #expect(text.count < VaultInstructions.maxServerCharacters + 1_500)
        #expect(text.contains("call get_vault_instructions"))
        let tool = try await local.call("get_vault_instructions")
        #expect(tool.data?["text"]?.stringValue == long)
        #expect(tool.data?["truncated"]?.boolValue == false)
    }

    @Test func aLockedFileIsNeverPassedOn() async throws {
        // The note was locked: only the locked file is there.
        let locked = try await WritableLocal(
            writes: true,
            prepare: { root in
                try Data("N62LOCK 1\nzašifrováno".utf8).write(to: root.appendingPathComponent("AGENTS.md.n62lock"))
            })
        #expect(try await locked.instructions().contains("Rules of this vault") == false)
        // The payload of a locked note saved under the plain name.
        let payload = try await WritableLocal(
            writes: true,
            prepare: { root in
                try Data("N62LOCK 1\ntajné".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
            })
        let text = try await payload.instructions()
        #expect(!text.contains("tajné") && !text.contains("N62LOCK"))
        let tool = try await payload.call("get_vault_instructions")
        #expect(tool.data?["found"]?.boolValue == false)
        // The plain file and a locked one side by side: the plain one is replaced by the lock, so nothing is passed.
        let both = try await WritableLocal(
            writes: true,
            prepare: { root in
                try Data("staré pravidlo".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
                try Data("N62LOCK 1\nx".utf8).write(to: root.appendingPathComponent("AGENTS.md.n62lock"))
            })
        #expect(try await both.instructions().contains("staré pravidlo") == false)
    }

    @Test func aSymbolicLinkIsNotFollowed() async throws {
        let local = try await WritableLocal(
            writes: true,
            prepare: { root in
                let outside = root.deletingLastPathComponent().appendingPathComponent("outside.md")
                try Data("mimo vault".utf8).write(to: outside)
                try FileManager.default.createSymbolicLink(
                    at: root.appendingPathComponent("AGENTS.md"), withDestinationURL: outside)
            })
        #expect(try await local.instructions().contains("mimo vault") == false)
    }

    @Test func theRulesOfAFolderComeAfterTheRulesOfItsParents() async throws {
        let local = try await WritableLocal(
            writes: true,
            prepare: { root in
                let write = { (path: String, text: String) in
                    let url = root.appendingPathComponent(path)
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(text.utf8).write(to: url)
                }
                try write("AGENTS.md", "Kořen")
                try write("Projekty/AGENTS.md", "Projekty")
                try write("Projekty/Dům/AGENTS.md", "Dům")
                try write("Jiné/AGENTS.md", "Jiné")
            })
        let note = try await local.call("get_vault_instructions", ["path": "Projekty/Dům/Plán.md"])
        #expect(!note.isError, "\(note.text)")
        let text = note.data?["text"]?.stringValue ?? ""
        #expect(text.contains("Kořen") && text.contains("Projekty") && text.contains("Dům"))
        #expect(!text.contains("Jiné"))
        #expect(text.range(of: "Kořen")!.lowerBound < text.range(of: "Dům")!.lowerBound)
        #expect(
            note.data?["files"]?.arrayValue?.compactMap(\.stringValue)
                == ["AGENTS.md", "Projekty/AGENTS.md", "Projekty/Dům/AGENTS.md"])
        #expect(note.data?["path"]?.stringValue == "Projekty/Dům/AGENTS.md")
        // A folder works like a note in it; no path is the root.
        let folder = try await local.call("get_vault_instructions", ["path": "Projekty"])
        #expect(folder.data?["files"]?.arrayValue?.count == 2)
        let root = try await local.call("get_vault_instructions")
        #expect(root.data?["text"]?.stringValue == "Kořen")
        // The server tells the agent about the root file only; the tool has the rest.
        #expect(try await local.instructions().contains("Dům") == false)
    }

    @Test func aFolderWhoseNameEndsInMdIsStillAFolder() async throws {
        let local = try await WritableLocal(
            writes: true,
            prepare: { root in
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent("Research.md"), withIntermediateDirectories: true)
                try Data("Kořen".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
                try Data("Výzkum".utf8).write(to: root.appendingPathComponent("Research.md/AGENTS.md"))
            })
        let folder = try await local.call("get_vault_instructions", ["path": "Research.md"])
        #expect(folder.data?["files"]?.arrayValue?.compactMap(\.stringValue) == ["AGENTS.md", "Research.md/AGENTS.md"])
        // A note of that name that does not exist as a folder is still a note in the root.
        let note = try await local.call("get_vault_instructions", ["path": "Other.md"])
        #expect(note.data?["files"]?.arrayValue?.count == 1)
    }

    @Test func aLockedFileOfAFolderIsSkippedAndOneOfAnExcludedFolderIsNotReachable() async throws {
        let local = try await WritableLocal(
            writes: true,
            prepare: { root in
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent("Tajné"), withIntermediateDirectories: true)
                try Data("Kořen".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
                try Data("N62LOCK 1\ntajné".utf8).write(to: root.appendingPathComponent("Tajné/AGENTS.md"))
            })
        let result = try await local.call("get_vault_instructions", ["path": "Tajné/x.md"])
        #expect(result.data?["text"]?.stringValue == "Kořen")
        #expect(result.data?["files"]?.arrayValue?.count == 1)
        let bad = try await local.call("get_vault_instructions", ["path": "../x.md"])
        #expect(bad.isError)
        let unknown = try await local.call("get_vault_instructions", ["folder": "x"])
        #expect(unknown.isError)
    }

    @Test func aChangedFileReachesTheNextClient() async throws {
        let local = try await WritableLocal(writes: false)
        #expect(try await local.instructions().contains("Nové pravidlo") == false)
        try local.env.write("AGENTS.md", "Nové pravidlo")
        #expect(try await local.instructions().contains("Nové pravidlo"))
    }

    /// The server of the app: the mark of a journal goes with the folder an agent moves (ADR 0015).
    @Test func moveFolderTakesTheMarkOfAJournalAlong() async throws {
        let local = try await WritableLocal(writes: true)
        try local.env.write("Trips/Norway/2026-12-10.md", "entry\n")
        let store = JournalStore(vault: local.env.vault)
        try store.create(JournalSettings(path: "Trips/Norway", agents: true), forbidding: [])
        let result = try await local.call("move_folder", ["from": "Trips", "to": "Travel"])
        #expect(!result.isError)
        #expect(store.marks().journals == [JournalSettings(path: "Travel/Norway", agents: true)])
    }
}
