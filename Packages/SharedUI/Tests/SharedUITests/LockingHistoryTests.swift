import Foundation
import MCPKit
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// Docs/16: nothing of a note goes to the version history once its locking has begun. The writes come here from a step
/// of the locking itself, so they are always in the middle of it.
@MainActor
@Suite struct LockingHistoryTests {
    private static let note = "# Plan\n- [ ] Buy milk\n- [x] \(secret)\n"

    private func session(_ folder: TempFolder, _ support: TempFolder) async throws -> (VaultSession, URL) {
        let history = support.url.appendingPathComponent("history")
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            indexLocation: .directory(support.url.appendingPathComponent("index")), lockServices: lockServices(),
            versionHistoryDirectory: history)
        await session.start()
        await session.waitForIndex()
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return (session, history)
    }

    private func versions(_ history: URL, _ path: String) async throws -> [HistoryVersion] {
        try await SharedVersionHistories.history(directory: history, deviceName: SyncServices.deviceName())
            .versions(of: path)
    }

    @Test func aCleanupAndARestoreAreRefusedWhileTheNoteIsBeingLocked() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("Plan.md", Self.note)
        let (session, history) = try await session(folder, support)
        defer { session.stop() }
        var steps = 0
        _ = session.addProtectionStep { (_: [String]) async throws in
            steps += 1
            #expect(try await session.deleteCompletedTasks(inNote: "Plan.md") == 0)
            await #expect(throws: NoteRestoreFailure.unavailable) {
                try await session.restoreNote(at: "Plan.md", to: "# Older\n")
            }
            #expect(try await self.versions(history, "Plan.md").isEmpty)
        }
        try await session.lockNote("Plan.md")
        #expect(steps == 1 && folder.exists("Plan.md.n62lock") && !folder.exists("Plan.md"))
        #expect(try await versions(history, "Plan.md").isEmpty)
    }

    @Test func anAgentIsRefusedWhileTheNoteIsBeingLocked() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("Plan.md", Self.note)
        let (session, history) = try await session(folder, support)
        defer { session.stop() }
        let agent = AgentVaultHistory(directory: history)
        _ = session.addProtectionStep { try await agent.forgetAgentVersionsOrThrow(of: $0) }
        let server = MCPServer(
            info: MCPServerInfo(name: "test", version: "0"),
            tools: noteWriteTools(
                NoteWriteConfiguration(
                    notes: NoteToolsConfiguration(vault: session.vault, index: try #require(session.index)),
                    history: agent, audit: AgentWriteAudit(directory: support.url, vault: "Test")),
                actor: WriteActor(name: "agent")))
        var answer = ""
        _ = session.addProtectionStep { (_: [String]) async throws in
            let call: MCPKit.JSONValue = [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": [
                    "name": "edit_note", "arguments": ["path": "Plan.md", "old_text": "# Plan", "new_text": "# New"],
                    "_meta": [
                        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                        "io.modelcontextprotocol/clientCapabilities": [:],
                    ],
                ],
            ]
            answer = await server.handle(line: call.serialized()).map { String(bytes: $0, encoding: .utf8) ?? "" } ?? ""
        }
        try await session.lockNote("Plan.md")
        #expect(answer.contains("being locked"), "\(answer)")
        #expect(folder.exists("Plan.md.n62lock"))
        #expect(try await versions(history, "Plan.md").isEmpty)
    }

    /// The hold ends when the locking is refused: the note is written and its versions are kept again.
    @Test func aRefusedLockingLetsGoOfTheNote() async throws {
        struct Refusal: Error {}
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("Plan.md", Self.note)
        let (session, history) = try await session(folder, support)
        defer { session.stop() }
        let remove = session.addProtectionStep { (_: [String]) async throws in throw Refusal() }
        await #expect(throws: NoteLockFailure.self) { try await session.lockNote("Plan.md") }
        remove()
        #expect(session.pathsBeingLocked.isEmpty && folder.exists("Plan.md"))
        #expect(try await session.deleteCompletedTasks(inNote: "Plan.md") == 1)
        #expect(try await versions(history, "Plan.md").count == 2)
    }

    /// The versions of a note that was moved are on their way to its new path; the locking waits for them.
    @Test func versionsThatFollowAMoveAreForgottenWithTheNote() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        try folder.write("Plan.md", Self.note)
        let (session, history) = try await session(folder, support)
        defer { session.stop() }
        let store = SharedVersionHistories.history(directory: history, deviceName: SyncServices.deviceName())
        try await store.preserve(path: "Old.md", data: Data(secret.utf8), reason: .saved)
        session.versionHistoryMove = Task {
            try? await Task.sleep(for: .milliseconds(100))
            await HistoryMoves.apply([("Old.md", "Plan.md")], to: store)
        }
        _ = session.addProtectionStep { (_: [String]) async throws in
            #expect(try await self.versions(history, "Old.md").isEmpty)
        }
        try await session.lockNote("Plan.md")
        #expect(try await versions(history, "Plan.md").isEmpty)
    }
}
