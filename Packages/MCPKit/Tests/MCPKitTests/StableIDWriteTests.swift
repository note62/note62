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
}
