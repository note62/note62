import Foundation
import IndexKit
import MCPKit
import Testing
import VaultKit

@testable import SharedUI

/// What the MCP server of the app can be made to say about a locked note (docs/16 "Co zamčená poznámka nedělá",
/// docs/08): its content never, whatever tool and whatever arguments, with the session locked or unlocked.
@MainActor
@Suite struct LockedNoteMCPExposureTests {
    /// The server a local agent gets: the read tools and the write tools, over the vault and the index of the session.
    private final class Server: @unchecked Sendable {
        let server: MCPServer
        private var nextID = 1

        @MainActor init(_ vault: ExposedVault) {
            let notes = NoteToolsConfiguration(vault: vault.vault, index: vault.index, excludedFolders: [])
            let write = NoteWriteConfiguration(
                notes: notes, serializer: LocalWriteSerializer(), history: NoHistory(), audit: NoAudit())
            server = MCPServer(
                info: MCPServerInfo(name: "test", version: "0"),
                tools: readOnlyNoteTools(notes) + noteWriteTools(write, actor: WriteActor(name: "test")))
        }

        /// The text of the answer (errors included).
        func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> (isError: Bool, text: String) {
            nextID += 1
            let line: JSONValue = [
                "jsonrpc": "2.0", "id": .int(nextID), "method": "tools/call",
                "params": [
                    "name": .string(tool), "arguments": .object(arguments),
                    "_meta": [
                        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                        "io.modelcontextprotocol/clientCapabilities": [:],
                    ],
                ],
            ]
            guard let data = await server.handle(line: line.serialized()), let response = JSONValue.parse(data) else {
                return (true, "")
            }
            let result = response["result"]
            let text =
                result?["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: "\n") ?? ""
            let structured =
                result?["structuredContent"].flatMap { String(bytes: $0.serialized(), encoding: .utf8) } ?? ""
            return (
                result?["isError"]?.boolValue ?? true,
                text + "\n" + structured + "\n" + (response["error"].map { String(describing: $0) } ?? "")
            )
        }
    }

    private struct NoHistory: NoteVersionRecorder {
        func preserve(path: String, data: Data, tool: String, protecting: [String]) async throws -> String? { nil }
        func forget(version: String) async throws {}
        func forget(path: String) async throws {}
    }

    private struct NoAudit: WriteAuditSink {
        func prepare() async throws {}
        func append(_ entry: WriteAuditEntry) async throws {}
    }

    private func readCalls() -> [(String, [String: JSONValue])] {
        [
            ("search_notes", ["query": "\(Canary.stem)"]),
            ("search_notes", ["query": "\"\(Canary.body)\""]),
            ("search_notes", ["query": "tajny plan"]),
            ("search_notes", ["query": "Tajny"]),
            ("read_note", ["path": "Secret.md.n62lock"]),
            ("read_note", ["path": "Secret.md"]),
            ("read_note", ["path": "Secret.md.n62lock", "start_line": 1, "end_line": 5]),
            ("list_notes", [:]),
            ("list_notes", ["tag": "\(Canary.tag)"]),
            ("list_notes", ["limit": 100]),
            ("get_backlinks", ["path": "Public.md"]),
            ("get_backlinks", ["path": "Secret.md.n62lock"]),
            ("get_backlinks", ["path": "Secret.md"]),
            ("list_tasks", [:]),
            ("list_tasks", ["view": "upcoming"]),
            ("list_tasks", ["view": "today"]),
            ("list_tasks", ["view": "no_date"]),
            ("list_tasks", ["tag": "\(Canary.tag)"]),
            ("list_tags", [:]),
        ]
    }

    private func writeCalls() -> [(String, [String: JSONValue])] {
        [
            ("append_to_note", ["path": "Secret.md.n62lock", "text": "z"]),
            ("append_to_note", ["path": "Secret.md", "text": "z"]),
            ("edit_note", ["path": "Secret.md.n62lock", "old_text": "\(Canary.body)", "new_text": "x"]),
            ("edit_note", ["path": "Secret.md", "old_text": "\(Canary.body)", "new_text": "x"]),
            ("move_note", ["from": "Secret.md.n62lock", "to": "Elsewhere.md"]),
            ("move_note", ["from": "Secret.md", "to": "Elsewhere.md"]),
            ("move_note", ["from": "Public.md", "to": "Secret.md"]),
            ("create_note", ["path": "Secret.md", "content": "# Takeover\n"]),
            ("add_task", ["text": "z", "path": "Secret.md"]),
            ("add_task", ["text": "z", "path": "Secret.md.n62lock"]),
            ("update_task", ["path": "Secret.md", "line": 10, "expected_text": "\(Canary.task)", "state": "done"]),
            ("update_task", ["path": "Secret.md.n62lock", "line": 1, "expected_text": "x", "state": "done"]),
        ]
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func noReadToolShowsAnythingOfALockedNote(unlocked: Bool) async throws {
        let vault = try await ExposedVault(unlocked: unlocked)
        defer { vault.stop() }
        let server = Server(vault)
        for (tool, arguments) in readCalls() {
            let answer = await server.call(tool, arguments)
            #expect(Canary.leaks(in: answer.text).isEmpty, "\(tool) \(arguments): \(answer.text)")
        }
        // The note is listed by its name, as locked, and cannot be read.
        let listing = await server.call("list_notes", ["limit": 100])
        #expect(listing.text.contains("n62lock"))
        let read = await server.call("read_note", ["path": "Secret.md.n62lock"])
        #expect(read.isError)
        #expect(read.text.lowercased().contains("locked"))
        let search = await server.call("search_notes", ["query": "\(Canary.stem)"])
        #expect(!search.text.contains("Secret"))
        // Public.md links to the secret note and the secret note links to Public.md: the second is not known.
        let backlinks = await server.call("get_backlinks", ["path": "Public.md"])
        #expect(!backlinks.text.contains("Secret"))
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func noWriteToolChangesOrReplacesALockedNote(unlocked: Bool) async throws {
        let vault = try await ExposedVault(unlocked: unlocked)
        defer { vault.stop() }
        let server = Server(vault)
        let before = try vault.lockedFile()
        let publicBefore = try fileBytes(vault.folder, "Public.md")

        for (tool, arguments) in writeCalls() {
            let answer = await server.call(tool, arguments)
            #expect(answer.isError, "\(tool) \(arguments) must be refused: \(answer.text)")
            #expect(Canary.leaks(in: answer.text).isEmpty, "\(tool): \(answer.text)")
        }
        #expect(try vault.lockedFile() == before, "the locked file is untouched")
        #expect(try fileBytes(vault.folder, "Public.md") == publicBefore)
        #expect(!vault.folder.exists("Secret.md"), "no plain note under the name of the locked one")
        #expect(!vault.folder.exists("Elsewhere.md"))
        #expect(filesContaining(Canary.stem, below: vault.folder.url).isEmpty)
    }
}
