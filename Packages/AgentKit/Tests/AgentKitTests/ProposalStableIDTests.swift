import Foundation
import IndexKit
import Testing
import VaultKit

@testable import AgentKit

/// The stable note ID of an applied proposal (docs/02-format.md, "Stálé ID poznámky").
@Suite("Proposals and the stable note ID")
struct ProposalStableIDTests {
    static let own = "8d1c2b3a-4e5f-4a6b-9c7d-0e1f2a3b4c5d"

    @Test func aCreatedNoteGetsItsOwnID() async throws {
        let env = try await Env()
        let first = await env.call("create_note", ["path": "A.md", "content": "# A", "summary": "s"])
        let second = await env.call("create_note", ["path": "B.md", "content": "# B", "summary": "s"])
        #expect(!first.isError && !second.isError)
        let one = try env.read("A.md")
        let two = try env.read("B.md")
        #expect(one.hasPrefix("---\nid: ") && one.hasSuffix("---\n# A\n"))
        #expect(StableNoteID.hasID(one) && StableNoteID.hasID(two))
        #expect(one.split(separator: "\n")[1] != two.split(separator: "\n")[1])
    }

    @Test func aCreatedNoteKeepsTheIDTheAgentWrote() async throws {
        let env = try await Env()
        let text = "---\nid: \(Self.own)\n---\n# A\n"
        _ = await env.call("create_note", ["path": "A.md", "content": .string(text), "summary": "s"])
        #expect(try env.read("A.md") == text)
    }

    @Test func anEditThatDropsTheIDLineKeepsTheID() async throws {
        let text = "---\nid: \(Self.own)\n---\n# Plan\n"
        let env = try await Env(files: ["Plan.md": text])
        let result = await env.call(
            "propose_edit",
            ["path": "Plan.md", "old_text": .string("id: \(Self.own)\n"), "new_text": "", "summary": "s"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.read("Plan.md") == text)
    }

    @Test func anEditKeepsAnIDThatIsNoUUID() async throws {
        let text = "---\nid: plan-2027\n---\n# Plan\n\nOld\n"
        let env = try await Env(files: ["Plan.md": text])
        let result = await env.call(
            "propose_edit", ["path": "Plan.md", "old_text": "Old", "new_text": "New", "summary": "s"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.read("Plan.md") == "---\nid: plan-2027\n---\n# Plan\n\nNew\n")
    }

    @Test func anEditOfANoteWithoutAnIDDoesNotAddOne() async throws {
        let env = try await Env(files: ["Plan.md": "# Plan\n\nOld\n"])
        _ = await env.call("propose_edit", ["path": "Plan.md", "old_text": "Old", "new_text": "New", "summary": "s"])
        #expect(try env.read("Plan.md") == "# Plan\n\nNew\n")
    }
}
