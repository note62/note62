import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// A journal an agent deletes keeps its mark in the trash, and one that is closed to agents stays closed there (ADR 0015).
@Suite struct JournalTrashToolTests {
    private static let open = JournalSettings(path: "Trip", lockAfter: 300, agents: true)

    private func vault(_ settings: JournalSettings = open) async throws -> WriteEnv {
        try await WriteEnv(prepare: { root in
            for (path, text) in [("Trip/a.md", "needle\n"), ("Trip/2026/b.md", "- [ ] entrytask\n")] {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            try JournalStore(vault: try Vault.open(at: root)).create(settings, forbidding: [])
        })
    }

    private func journals(_ env: WriteEnv) -> [JournalSettings] { JournalStore(vault: env.env.vault).marks().journals }

    @Test func aDeletedJournalComesBackAsAJournal() async throws {
        let env = try await vault()
        #expect(!(await env.call("delete_folder", ["path": "Trip"])).isError)
        #expect(journals(env).isEmpty)
        try await env.env.sync()
        #expect(!(try await env.env.index.allTasks()).contains { $0.task.text == "entrytask" })
        #expect(await env.call("list_trash").text.contains("Trip/a.md"))
        let restored = await env.call("restore_from_trash", ["path": ".trash/Trip/a.md"])
        #expect(!restored.isError, "\(restored.text)")
        #expect(env.exists("Trip/a.md") && journals(env) == [Self.open])
    }

    @Test func anOrdinaryFolderOfTheNameDoesNotGetTheEntries() async throws {
        let env = try await vault()
        #expect(!(await env.call("delete_folder", ["path": "Trip"])).isError)
        #expect(!(await env.call("create_note", ["path": "Trip/plain.md", "content": "x"])).isError)
        for path in ["a.md", "2026/b.md"] {
            let restored = await env.call("restore_from_trash", ["path": .string(".trash/Trip/" + path)])
            #expect(!restored.isError, "\(restored.text)")
            #expect(env.exists("Trip (obnoveno)/" + path))
        }
        #expect(journals(env).map(\.path) == ["Trip (obnoveno)"])
    }

    @Test(arguments: ["closed", "protected", "damaged"])
    func agentsDoNotSeeAClosedJournalInTheTrash(state: String) async throws {
        let env = try await vault(JournalSettings(path: "Trip", agents: state != "closed"))
        try env.env.vault.moveToTrash("Trip")
        let id = JournalStore.identifier(for: "Trip")
        func write(_ path: String, _ text: String) throws {
            let url = env.root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        if state == "protected" { try write(".note62/locked-folders/\(id).json", #"{"version":1,"path":"Trip"}"#) }
        if state == "damaged" { try write(".trash/.trash-journals/\(id).json", "not json") }
        let list = await env.call("list_trash")
        #expect(!list.isError && !list.text.contains("Trip"))
        #expect((await env.call("restore_from_trash", ["path": ".trash/Trip/a.md"])).isError)
        #expect(!(await env.call("empty_trash", ["confirm": true])).isError)
        #expect(env.exists(".trash/Trip/a.md") && !env.exists("Trip"))
    }

    @Test func anEmptiedTrashKeepsNoMark() async throws {
        let env = try await vault()
        #expect(!(await env.call("delete_folder", ["path": "Trip"])).isError)
        #expect(!(await env.call("empty_trash", ["confirm": true])).isError)
        #expect(!env.exists(".trash/.trash-journals") && !env.exists(".trash/Trip"))
    }
}
