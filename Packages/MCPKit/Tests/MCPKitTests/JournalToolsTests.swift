import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// A journal closed to agents does not exist for the tools, with its attachments, and nothing is written into it, out
/// of it or over it (ADR 0015).
@Suite struct JournalToolsTests {
    private static let entry = "Trip/2026-12-29.md"

    private func vault(agents: Bool = false) async throws -> WriteEnv {
        try await WriteEnv(prepare: { root in
            func write(_ path: String, _ text: String) throws {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            try write(
                Self.entry,
                "---\nhabit: daily\n---\n# Entry\n\nneedle [[Uvod]] #onlyjournal\n\n- [ ] entrytask\n")
            try write("Trip/attachments/list.csv", "a,b\n")
            try write("Holder/Diary/2026-12-29.md", "inner\n")
            let store = JournalStore(vault: try Vault.open(at: root))
            try store.create(JournalSettings(path: "Trip", agents: agents), forbidding: [])
            try store.create(JournalSettings(path: "Holder/Diary"), forbidding: [])
        })
    }

    @Test func theReadToolsDoNotSeeAClosedJournal() async throws {
        let env = try await vault()
        #expect(await env.call("search_notes", ["query": "needle"]).items.isEmpty)
        #expect(await env.call("search_notes", ["query": "needle", "folder": "Trip"]).items.isEmpty)
        #expect(await env.call("read_note", ["path": .string(Self.entry)]).text == "Note not found: \(Self.entry)")
        #expect(await env.call("get_outline", ["path": .string(Self.entry)]).isError)
        #expect(await env.call("get_habit", ["path": .string(Self.entry)]).isError)
        let root = await env.call("list_notes", ["limit": 100])
        #expect(!root.isError && !root.paths.contains("Trip"))
        #expect(await env.call("list_notes", ["folder": "trip"]).items.isEmpty)
        #expect(!(await env.call("get_backlinks", ["path": "Uvod.md"]).paths.contains(Self.entry)))
        #expect(await env.call("list_tags", ["prefix": "onlyjournal"]).items.isEmpty)
        #expect(!(await env.call("list_tasks", ["view": "no-date"]).text.contains("entrytask")))
    }

    @Test(
        arguments: [
            ("create_note", ["path": "Trip/New.md", "content": "x"]),
            ("append_to_note", ["path": "Trip/2026-12-29.md", "text": "x"]),
            ("edit_note", ["path": "trip/2026-12-29.md", "old_text": "needle", "new_text": "x"]),
            ("move_note", ["from": "Trip/2026-12-29.md", "to": "Out.md"]),
            ("move_note", ["from": "Uvod.md", "to": "Trip/Uvod.md"]),
            ("delete_note", ["path": "Trip/2026-12-29.md"]),
            ("move_file", ["from": "Trip/attachments/list.csv", "to": "attachments/list.csv"]),
            ("delete_file", ["path": "Trip/attachments/list.csv"]),
            ("create_folder", ["path": "Trip/Sub"]),
            ("move_folder", ["from": "Trip", "to": "Trip2"]),
            ("delete_folder", ["path": "Trip"]),
            ("move_folder", ["from": "Holder", "to": "Holder2"]),
            ("delete_folder", ["path": "Holder"]),
        ] as [(String, [String: JSONValue])])
    func theWriteToolsRefuseAClosedJournal(tool: String, arguments: [String: JSONValue]) async throws {
        let env = try await vault()
        let result = await env.call(tool, arguments)
        #expect(result.isError)
        #expect(!result.text.contains("needle"))
        #expect(try env.text(Self.entry).contains("needle"))
        for path in ["Uvod.md", "Trip/attachments/list.csv", "Holder/Diary/2026-12-29.md"] {
            #expect(env.exists(path))
        }
        for path in ["Trip/New.md", "Out.md", "Trip/Uvod.md", "attachments/list.csv", "Trip/Sub", "Trip2", "Holder2"] {
            #expect(!env.exists(path))
        }
    }

    @Test func theSwitchHoldsForAServerThatRuns() async throws {
        let env = try await vault(agents: true)
        let store = JournalStore(vault: env.env.vault)
        #expect(await env.call("read_note", ["path": .string(Self.entry)]).text.contains("needle"))
        try store.save(JournalSettings(path: "Trip", agents: false))
        #expect(await env.call("read_note", ["path": .string(Self.entry)]).isError)
        try store.save(JournalSettings(path: "Trip", agents: true))
        #expect(!(await env.call("read_note", ["path": .string(Self.entry)]).isError))
    }

    @Test func aMarkThatCannotBeReadStopsReadingAndWritingWithTheReason() async throws {
        let env = try await vault()
        try env.env.write(".note62/journals/damaged.json", "damaged")
        for (tool, arguments) in [
            ("search_notes", ["query": "needle"]), ("read_note", ["path": "Uvod.md"]), ("list_notes", [:]),
            ("list_habits", [:]), ("create_note", ["path": "New.md", "content": "x"]),
        ] as [(String, [String: JSONValue])] {
            let result = await env.call(tool, arguments)
            #expect(result.isError && result.text == JournalAgentAccess.unreadableMessage)
        }
        #expect(!env.exists("New.md"))
    }
}
