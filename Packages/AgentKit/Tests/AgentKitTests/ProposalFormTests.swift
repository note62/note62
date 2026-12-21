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
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2\nthree", "summary": "s"]
            )
            .proposal)
        try await env.proposals.approve(id: proposal.id)
        let value1 = try bytes(env, "Plan.md")
        #expect(value1 == Data("\u{FEFF}# Plan\r\none\r\n2\r\nthree\r\n".utf8))
    }

    @Test func approvingAHandEditedTextKeepsTheForm() async throws {
        let env = try await Env(files: ["Plan.md": "one\r\ntwo\r\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "one", "new_text": "1", "summary": "s"]
            )
            .proposal)
        try await env.proposals.approve(id: proposal.id, editedText: "uno\ntwo\n")
        let value2 = try bytes(env, "Plan.md")
        #expect(value2 == Data("uno\r\ntwo\r\n".utf8))
    }

    @Test func aHandEditedTextWithoutAFinalNewlineKeepsTheNoteWithoutOne() async throws {
        let env = try await Env(files: ["Plan.md": "one\r\ntwo"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "one", "new_text": "1", "summary": "s"]
            )
            .proposal)
        try await env.proposals.approve(id: proposal.id, editedText: "uno\ntwo")
        let after = try bytes(env, "Plan.md")
        #expect(after == Data("uno\r\ntwo".utf8))
    }

    @Test func aNewNoteIsPlain() async throws {
        let env = try await Env(files: [:])
        let proposal = try #require(
            await env.pendingProposal("create_note", ["path": "New.md", "content": "\u{FEFF}a\r\nb", "summary": "s"])
                .proposal)
        try await env.proposals.approve(id: proposal.id)
        let value3 = try bytes(env, "New.md")
        // Plain: no BOM, LF; the stable ID frontmatter comes first (docs/02).
        let plain = String(bytes: value3, encoding: .utf8) ?? ""
        #expect(plain.hasPrefix("---\nnote62-id: ") && plain.hasSuffix("\n---\na\nb\n") && !plain.contains("\r"))
    }

    @Test func aNoteWithMixedEndingsKeepsThemLineByLine() async throws {
        let env = try await Env(files: ["Plan.md": "one\r\ntwo\nthree\r\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"]
            )
            .proposal)
        try await env.proposals.approve(id: proposal.id)
        let value4 = try bytes(env, "Plan.md")
        #expect(value4 == Data("one\r\n2\nthree\r\n".utf8))
    }
}
