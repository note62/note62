import Foundation
import Testing
import VaultKit

@testable import AgentKit

/// An approved proposal changes a note that was written by another editor without touching its form: the BOM and the
/// line endings stay (issue 252).
@Suite("Proposals keep the form of the note")
struct ProposalFormTests {
    private func bytes(_ env: Env, _ path: String) throws -> Data {
        try Data(contentsOf: env.root.appendingPathComponent(path))
    }

    @Test func approvingAnEditKeepsTheBOMAndCRLF() async throws {
        let env = try await Env(files: ["Plan.md": "\u{FEFF}# Plan\r\none\r\ntwo\r\n"])
        let proposal = try #require(
            await env.call(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2\nthree", "summary": "s"]
            )
            .proposal)
        try await env.proposals.approve(id: proposal.id)
        #expect(try bytes(env, "Plan.md") == Data("\u{FEFF}# Plan\r\none\r\n2\r\nthree\r\n".utf8))
    }

    @Test func approvingAHandEditedTextKeepsTheForm() async throws {
        let env = try await Env(files: ["Plan.md": "one\r\ntwo\r\n"])
        let proposal = try #require(
            await env.call("propose_edit", ["path": "Plan.md", "old_text": "one", "new_text": "1", "summary": "s"])
                .proposal)
        try await env.proposals.approve(id: proposal.id, editedText: "uno\ntwo\n")
        #expect(try bytes(env, "Plan.md") == Data("uno\r\ntwo\r\n".utf8))
    }

    @Test func aNewNoteIsPlain() async throws {
        let env = try await Env(files: [:])
        let proposal = try #require(
            await env.call("create_note", ["path": "New.md", "content": "\u{FEFF}a\r\nb", "summary": "s"]).proposal)
        try await env.proposals.approve(id: proposal.id)
        #expect(try bytes(env, "New.md") == Data("a\nb\n".utf8))
    }

    @Test func aNoteWithMixedEndingsKeepsThemLineByLine() async throws {
        let env = try await Env(files: ["Plan.md": "one\r\ntwo\nthree\r\n"])
        let proposal = try #require(
            await env.call("propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"])
                .proposal)
        try await env.proposals.approve(id: proposal.id)
        #expect(try bytes(env, "Plan.md") == Data("one\r\n2\nthree\r\n".utf8))
    }
}
