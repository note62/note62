import Foundation
import IndexKit
import MarkdownKit
import Testing
import VaultKit

@testable import MCPKit

/// The stable ID of a note and the write tools (docs/02, "Stable note ID"): a rewrite never drops it, also in note62d;
/// only where the app runs the tools does a note get one (a new note a random ID, a rewritten note without one the ID
/// derived from its path).
@Suite(.serialized, .timeLimit(.minutes(1))) struct StableIDWriteTests {
    private static let path = "Plan.md"
    private static let own = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"
    private static let withID = "---\nnote62-id: \(own)\ntitle: Plán\n---\n# Plán\n\nText\n"

    private func env(_ text: String = withID, assigns: Bool = false) async throws -> WriteEnv {
        try await WriteEnv(
            prepare: { root in try Data(text.utf8).write(to: root.appendingPathComponent(Self.path)) },
            configure: { $0.assignsStableIDs = assigns })
    }

    private func version(_ env: WriteEnv) async -> String {
        await env.call("read_note", ["path": .string(Self.path)]).data?["version"]?.stringValue ?? ""
    }

    private func state(_ env: WriteEnv, _ path: String = path) throws -> NoteIDState {
        NoteIdentity.state(in: try env.text(path))
    }

    @Test(arguments: [false, true])
    func writeNoteWithoutTheFrontmatterKeepsTheID(assigns: Bool) async throws {
        let env = try await env(assigns: assigns)
        let result = await env.call(
            "write_note", ["path": .string(Self.path), "content": "# Nový\n", "version": .string(await version(env))])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text(Self.path) == "---\nnote62-id: \(Self.own)\n---\n# Nový\n")
    }

    @Test func anEditThatRemovesTheLineKeepsTheID() async throws {
        let env = try await env()
        let result = await env.call(
            "edit_note",
            ["path": .string(Self.path), "old_text": .string("note62-id: \(Self.own)\n"), "new_text": ""])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text(Self.path) == Self.withID)
    }

    @Test func anotherValidIDIsTheNewID() async throws {
        let other = UUID().uuidString.lowercased()
        let env = try await env()
        let result = await env.call(
            "edit_note", ["path": .string(Self.path), "old_text": .string(Self.own), "new_text": .string(other)])
        #expect(!result.isError, "\(result.text)")
        #expect(try state(env) == .valid(try #require(UUID(uuidString: other))))
    }

    @Test func note62dDoesNotGiveIDs() async throws {
        let env = try await env("# Plán\n")
        let appended = await env.call("append_to_note", ["path": .string(Self.path), "text": "More"])
        #expect(!appended.isError, "\(appended.text)")
        #expect(try state(env) == .missing)
        let created = await env.call("create_note", ["path": "New.md", "content": "# New"])
        #expect(!created.isError, "\(created.text)")
        #expect(try state(env, "New.md") == .missing)
    }

    @Test func theAppGivesANewNoteARandomIDAndARewrittenOneTheDerivedID() async throws {
        let env = try await env("# Plán\n", assigns: true)
        let appended = await env.call("append_to_note", ["path": .string(Self.path), "text": "More"])
        #expect(!appended.isError, "\(appended.text)")
        #expect(try state(env) == .valid(StableNoteID.derived(path: Self.path)))
        _ = await env.call("create_note", ["path": "A.md", "content": "# A"])
        _ = await env.call("create_note", ["path": "B.md", "content": "# B"])
        guard case .valid(let first) = try state(env, "A.md"), case .valid(let second) = try state(env, "B.md") else {
            Issue.record("a new note has no ID")
            return
        }
        #expect(first != second)
        #expect(first != StableNoteID.derived(path: "A.md"))
    }

    /// A vault with a template of the daily notes that has a stable ID, and the role Journal.
    private func templateEnv(assigns: Bool) async throws -> WriteEnv {
        let env = try await WriteEnv(
            prepare: { root in
                for folder in ["Denik", ".note62", VaultSettings.defaultTemplatesFolder] {
                    try FileManager.default.createDirectory(
                        at: root.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
                }
                try Data(#"{"dailyTemplate":"Den"}"#.utf8).write(
                    to: root.appendingPathComponent(".note62/settings.json"))
                try Data("---\nnote62-id: \(Self.own)\ntags: [den]\n---\n# {{title}}\n".utf8).write(
                    to: root.appendingPathComponent(VaultSettings.defaultTemplatesFolder + "/Den.md"))
            },
            configure: { $0.assignsStableIDs = assigns })
        try env.env.vault.setFolderRole(.journal, to: "Denik")
        return env
    }

    @Test(arguments: [false, true])
    func aNoteFromATemplateNeverTakesItsID(assigns: Bool) async throws {
        let env = try await templateEnv(assigns: assigns)
        let created = await env.call("create_note", ["path": "M.md", "template": "Den"])
        #expect(!created.isError, "\(created.text)")
        let daily = await env.call("get_daily_note", ["date": "2026-12-24", "create": true])
        #expect(!daily.isError, "\(daily.text)")
        for path in ["M.md", "Denik/2026-12-24.md"] {
            let text = try env.text(path)
            #expect(text.contains("tags: [den]\n") && !text.contains(Self.own), "\(path): \(text)")
            #expect(StableNoteID.hasValidID(text) == assigns, "\(path): \(text)")
        }
    }

    @Test func theCreatedDailyNoteIsAnsweredAsItIsStored() async throws {
        let env = try await templateEnv(assigns: true)
        let daily = await env.call("get_daily_note", ["date": "2026-12-24", "create": true])
        let stored = try env.text("Denik/2026-12-24.md")
        #expect(StableNoteID.hasValidID(stored))
        #expect(daily.data?["content"]?.stringValue == stored)
        #expect(daily.data?["version"]?.stringValue == noteVersion(of: stored))
    }

    @Test(arguments: [false, true])
    func theNextOccurrenceIsReportedAtItsLineAfterTheID(assigns: Bool) async throws {
        let env = try await env("# Opakované\n\n- [ ] Zalít květiny every week @2026-12-10\n", assigns: assigns)
        let result = await env.call(
            "update_task", ["path": .string(Self.path), "line": 3, "expected_text": "Zalít květiny", "state": "done"])
        #expect(!result.isError, "\(result.text)")
        let lines = try env.text(Self.path).components(separatedBy: "\n")
        let next = try #require(result.data?["nextLine"]?.intValue)
        #expect(lines[next - 1] == "- [ ] Zalít květiny every week @2026-12-17")
        #expect(next == (assigns ? 6 : 3))
    }
}
