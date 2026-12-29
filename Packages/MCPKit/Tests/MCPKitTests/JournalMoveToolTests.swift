import Foundation
import TasksKit
import Testing
import VaultKit

@testable import MCPKit

/// `move_folder` takes the marks of the journals along (ADR 0015): the journal stays one under its new path.
@Suite struct JournalMoveToolTests {
    private static let settings = JournalSettings(path: "Trips/Norway", lockAfter: 300, recordPlace: true, agents: true)

    private func vault() async throws -> WriteEnv {
        try await WriteEnv(prepare: { root in
            let folder = root.appendingPathComponent("Trips/Norway")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("- [ ] entrytask @2026-12-10\n".utf8).write(to: folder.appendingPathComponent("2026-12-10.md"))
            try JournalStore(vault: try Vault.open(at: root)).create(Self.settings, forbidding: [])
        })
    }

    private func journals(_ env: WriteEnv) -> [JournalSettings] { JournalStore(vault: env.env.vault).marks().journals }

    private func overview(_ env: WriteEnv) async throws -> [String] {
        try await env.env.sync()
        return try await env.env.index.allTasks().map(\.task.text)
    }

    @Test(arguments: [
        ("Trips/Norway", "Trips/Sweden", "Trips/Sweden"), ("Trips/Norway", "Norway", "Norway"),
        ("Trips", "Travel/Old", "Travel/Old/Norway"), ("Trips/Norway", "Trips/norway", "Trips/norway"),
    ])
    func theJournalStaysAJournal(from: String, to: String, journal: String) async throws {
        let env = try await vault()
        #expect(!(try await overview(env)).contains("entrytask"))
        let result = await env.call("move_folder", ["from": .string(from), "to": .string(to)])
        #expect(!result.isError, "\(result.text)")
        var expected = Self.settings
        expected.path = journal
        #expect(journals(env) == [expected])
        #expect(env.exists(journal + "/2026-12-10.md"))
        #expect(!(try await overview(env)).contains("entrytask"))
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aMoveIsRefusedWhenTheMarksCannotBeWritten() async throws {
        let env = try await vault()
        let marks = env.root.appendingPathComponent(".note62/journals").path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: marks)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: marks) }
        let result = await env.call("move_folder", ["from": "Trips", "to": "Travel"])
        #expect(result.isError && result.text.contains("journal"))
        #expect(env.exists("Trips/Norway/2026-12-10.md") && !env.exists("Travel"))
        #expect(journals(env) == [Self.settings])
    }

    @Test func aJournalIsNotMovedIntoAnother() async throws {
        let env = try await vault()
        let other = JournalSettings(path: "Diary", agents: true)
        try FileManager.default.createDirectory(
            at: env.root.appendingPathComponent("Diary"), withIntermediateDirectories: true)
        try JournalStore(vault: env.env.vault).create(other, forbidding: [])
        let result = await env.call("move_folder", ["from": "Trips", "to": "Diary/Trips"])
        #expect(result.isError && result.text.contains("journal"))
        #expect(env.exists("Trips/Norway/2026-12-10.md") && !env.exists("Diary/Trips"))
        #expect(journals(env) == [other, Self.settings])
    }
}
