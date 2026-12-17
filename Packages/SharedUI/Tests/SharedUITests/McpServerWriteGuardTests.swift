import AgentKit
import EditorKit
import Foundation
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

private typealias JSONValue = MCPKit.JSONValue

/// What the write tools of the app keep out of harm's way: the audit log, the plain text in the history of a note
/// that gets locked, and what is typed in a note that is moved.
@MainActor
@Suite(.serialized) struct McpServerWriteGuardTests {
    private let defaults = UserDefaults(suiteName: "note62-mcp-write-guard-" + UUID().uuidString)!

    private func makeModel(support: TempFolder) throws -> McpServerModel {
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        defaults.set(Int(port), forKey: McpServerModel.portKey)
        let model = McpServerModel(store: InMemoryMCPTokenStore(), defaults: defaults)
        model.supportDirectory = support.url
        return model
    }

    private func call(
        _ model: McpServerModel, _ tool: String, _ arguments: [String: JSONValue], token: String? = nil
    ) async throws -> JSONValue? {
        let url = try #require(model.serverDescription?.url)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let params: JSONValue = [
            "name": .string(tool), "arguments": .object(arguments),
            "_meta": [
                "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                "io.modelcontextprotocol/clientCapabilities": [:],
            ],
        ]
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params]
        request.httpBody = message.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(try #require(token ?? model.token))", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        return JSONValue.parse(data)?["result"]
    }

    @Test func anAuditLogThatCannotBeWrittenRefusesTheChangeBeforeTheNoteIsTouched() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nText\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        // The log exists but is read-only now.
        let root = VaultSupportFolders.root(applicationSupport: support.url, vaultID: session.vault.id)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("mcp-audit.log")
        try Data().write(to: log)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: log.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: log.path) }

        let result = try await call(model, "edit_note", ["path": "A.md", "old_text": "Text", "new_text": "Změna"])
        #expect(result?["isError"] == true)
        #expect(try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8) == "# A\n\nText\n")
        session.stop()
    }

    @Test func thePlainTextOfAnAgentWriteDoesNotOutliveTheLockOfTheNote() async throws {
        let support = try TempFolder()
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let vault = try Vault.open(at: folder.url)
        let directory = support.url.appendingPathComponent("history")
        let agent = AgentVaultHistory(directory: directory)
        let history = SharedVersionHistories.history(directory: directory, deviceName: "test")
        _ = try await agent.preserve(path: "A.md", data: Data("agent A".utf8), tool: "edit_note", protecting: [])
        _ = try await agent.preserve(path: "B.md", data: Data("agent B".utf8), tool: "edit_note", protecting: [])
        try await history.preserve(path: "A.md", data: Data("sync A".utf8), reason: .replacedByRemote)

        // The note is being locked: what the agent kept goes, what the synchronization kept is its own to seal.
        await agent.forgetAgentVersions(of: ["A.md"])
        let a = try await history.versions(of: "A.md")
        #expect(a.map(\.reason) == [.replacedByRemote])
        #expect(try await history.versions(of: "B.md").count == 1)

        // A lock that was not told about the note: its plain file is gone and the locked one is there.
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("B.md"))
        try folder.write("B.md.n62lock", "N62LOCK 1\nx")
        await agent.forgetAgentVersionsOfLockedNotes(in: vault)
        #expect(try await history.versions(of: "B.md").isEmpty)
    }

    @Test func twoWindowsOfOneVaultShareTheAuditLogAndTheGate() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let support = try TempFolder()
        let first = try await makeIndexedSession(folder)
        let second = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: first, owner: NSObject())
        var http = ACPAgentCapabilities()
        http.mcpHTTP = true
        func token(_ session: VaultSession) throws -> String {
            guard case .http(_, _, let headers)? = model.acpServers(for: session, capabilities: http).first,
                let header = headers["Authorization"]
            else { throw TokenFailure() }
            return String(header.dropFirst("Bearer ".count))
        }
        let tokens = [try token(first), try token(second)]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 0..<20 {
                let agent = tokens[number % 2]
                group.addTask { [self] in
                    let result = try await call(
                        model, "create_note", ["path": .string("Agent/N\(number).md"), "content": "x\n"], token: agent)
                    #expect(result?["isError"] != true, "\(String(describing: result))")
                }
            }
            try await group.waitForAll()
        }
        let root = VaultSupportFolders.root(applicationSupport: support.url, vaultID: first.vault.id)
        let lines = try String(contentsOf: root.appendingPathComponent("mcp-audit.log"), encoding: .utf8)
            .split(separator: "\n")
        #expect(lines.count == 20)
        #expect(lines.allSatisfy { JSONValue.parse(Data($0.utf8)) != nil })
        first.stop()
        second.stop()
    }

    private struct TokenFailure: Error {}

    @Test func aVersionWhoseContentIsMissingIsNotTrustedAndIsKeptAgain() async throws {
        let support = try TempFolder()
        let directory = support.url.appendingPathComponent("history")
        let agent = AgentVaultHistory(directory: directory)
        let text = Data("old".utf8)
        _ = try await agent.preserve(path: "A.md", data: text, tool: "edit_note", protecting: [])
        // The content of the version is lost, the entry of the index stays.
        let blob = directory.appendingPathComponent("blobs/\(ContentHash.sha256Hex(text))")
        try FileManager.default.removeItem(at: blob)
        let id = try await agent.preserve(path: "A.md", data: text, tool: "edit_note", protecting: [])
        #expect(id != nil)
        #expect(FileManager.default.fileExists(atPath: blob.path))
        let history = SharedVersionHistories.history(directory: directory, deviceName: "test")
        #expect(try await history.versions(of: "A.md").count == 1)
    }

    @Test func lockingANoteMakesTheServerForgetWhatItsWritesKept() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nText\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        let edited = try await call(model, "edit_note", ["path": "A.md", "old_text": "Text", "new_text": "Změna"])
        #expect(edited?["isError"] != true, "\(String(describing: edited))")
        let history = SharedVersionHistories.history(
            directory: VaultSupportFolders.history(applicationSupport: support.url, vaultID: session.vault.id),
            deviceName: "test")
        #expect(try await history.versions(of: "A.md").count == 1)

        // What `lockNotes` does before the first file is encrypted: it tells the observers of the protection.
        try await session.protectHistory(of: ["A.md"])
        var gone = false
        for _ in 0..<100 where !gone {
            gone = (try? await history.versions(of: "A.md").isEmpty) ?? false
            if !gone { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(gone)
        session.stop()
    }

    @Test func theProtectionOfKeptVersionsDoesNotDependOnTheServerRunning() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nText\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let directory = VaultSupportFolders.history(applicationSupport: support.url, vaultID: session.vault.id)
        // A version an agent kept in an earlier run of the app.
        let agent = AgentVaultHistory(directory: directory)
        _ = try await agent.preserve(
            path: "A.md", data: Data("# A\n\nStarý text\n".utf8), tool: "edit_note", protecting: [])
        let history = SharedVersionHistories.history(directory: directory, deviceName: "test")
        #expect(try await history.versions(of: "A.md").count == 1)

        // The server is off (and so are the writes), the window only shows the vault.
        let model = try makeModel(support: support)
        model.attach(session: session, owner: NSObject())
        try await session.protectHistory(of: ["A.md"])
        var gone = false
        for _ in 0..<100 where !gone {
            gone = (try? await history.versions(of: "A.md").isEmpty) ?? false
            if !gone { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(gone)
        session.stop()
    }

    @Test func versionsOfARenamedNoteAreForgottenWhenSomethingIsLockedButThoseOfATrashedNoteStay() async throws {
        let support = try TempFolder()
        let folder = try TempFolder()
        try folder.write("B.md", "# renamed from A\n")
        try folder.write("Stays.md", "# stays\n")
        try folder.write("Gone.md", "# gone\n")
        let vault = try Vault.open(at: folder.url)
        try vault.moveToTrash("Gone.md")
        let directory = support.url.appendingPathComponent("history")
        let agent = AgentVaultHistory(directory: directory)
        let history = SharedVersionHistories.history(directory: directory, deviceName: "test")
        for path in ["A.md", "Stays.md", "Gone.md"] {
            _ = try await agent.preserve(path: path, data: Data("old".utf8), tool: "edit_note", protecting: [])
        }
        try await history.preserve(path: "A.md", data: Data("sync".utf8), reason: .replacedByRemote)

        await agent.forgetOrphanedAgentVersions(in: vault)
        // A was renamed (nothing is at its path, nothing in the trash): the agent's version goes, the sync's stays.
        #expect(try await history.versions(of: "A.md").map(\.reason) == [.replacedByRemote])
        #expect(try await history.versions(of: "Stays.md").count == 1)
        #expect(try await history.versions(of: "Gone.md").count == 1)
    }

    @Test func aLockIsRefusedWhenTheAgentVersionsCannotBeForgotten() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nText\n")
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let directory = VaultSupportFolders.history(applicationSupport: support.url, vaultID: session.vault.id)
        let agent = AgentVaultHistory(directory: directory)
        _ = try await agent.preserve(
            path: "A.md", data: Data("# A\n\nStarý text\n".utf8), tool: "edit_note", protecting: [])
        let history = SharedVersionHistories.history(directory: directory, deviceName: "test")
        let model = try makeModel(support: support)
        model.attach(session: session, owner: NSObject())

        // The folder of the history cannot be written (the permissions changed): nothing can be forgotten.
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        var seen: [HistoryProtectionStep] = []
        _ = session.observeGuardedProtection { _, step in
            seen.append(step)
            return 0
        }
        var refused = false
        do { try await session.protectHistory(of: ["A.md"]) } catch NoteLockFailure.failed { refused = true }
        #expect(refused, "the lock goes on although the plain text is still in the history")
        // What the conversations registered for the lock is taken back, the lock does not happen.
        #expect(seen.last == .retract, "\(seen)")
        #expect(try await history.versions(of: "A.md").count == 1)

        // Once the folder can be written again, the lock goes through and nothing readable is left.
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try await session.protectHistory(of: ["A.md"])
        #expect(try await history.versions(of: "A.md").isEmpty)
        session.stop()
    }

    @Test func anotherNoteTypedMeanwhileKeepsTheSharedAttachmentInPlace() async throws {
        let folder = try TempFolder()
        try folder.write("Stare/A.md", "# A\n\n![](obrazek.png)\n")
        try folder.write("B.md", "# B\n")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.url.appendingPathComponent("Stare/obrazek.png"))
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let model = try makeModel(support: support)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        let other = OpenNote(
            vault: session.vault, path: "B.md", text: try session.vault.readNote(at: "B.md"),
            autosaveDelay: .seconds(3600))
        let buffer = FakeBuffer()
        other.editor.attach(buffer)
        session.openNote = other
        // B uses the image too, but the link is typed and not saved yet.
        buffer.type("![](Stare/obrazek.png)\n", in: other)
        #expect(other.isDirty)

        let moved = try await call(model, "move_note", ["from": "Stare/A.md", "to": "Nove/A.md"])
        #expect(moved?["isError"] != true, "\(String(describing: moved))")
        #expect(!other.isDirty)
        // The note that still uses the image is saved before the plan is made, so the image does not go away.
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Stare/obrazek.png").path))
        session.stop()
    }

    @Test func whatIsTypedInANoteIsSavedBeforeAToolMovesIt() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "l1\nl2\n")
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
        session.openNote = note
        buffer.type("napsáno\n", in: note)
        #expect(note.isDirty)

        let moved = try await call(model, "move_note", ["from": "A.md", "to": "Nove/A.md"])
        #expect(moved?["isError"] != true, "\(String(describing: moved))")
        // The text typed meanwhile went with the note, and no editor is left that would write it to the old place.
        #expect(!note.isDirty)
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Nove/A.md"), encoding: .utf8).contains("napsáno"))
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("A.md").path))
        session.stop()
    }
}
