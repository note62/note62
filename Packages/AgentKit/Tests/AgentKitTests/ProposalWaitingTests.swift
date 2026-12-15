import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("Waiting for a proposal")
struct ProposalWaitingTests {
    private func makeProposal(_ env: Env, old: String = "two", new: String = "2") async throws -> EditProposal {
        try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": .string(old), "new_text": .string(new), "summary": "s"]
            )
            .proposal)
    }

    @Test func unknownProposalReturnsNil() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        #expect(await env.proposals.waitForResolution(id: UUID()) == nil)
    }

    @Test func waiterIsResumedByApproveAndReject() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let first = try await makeProposal(env)
        let waiting = Task { await env.proposals.waitForResolution(id: first.id) }
        try await Task.sleep(for: .milliseconds(50))
        try await env.proposals.approve(id: first.id)
        #expect(await waiting.value == .applied)

        let second = try await makeProposal(env, old: "one", new: "1")
        let rejected = Task { await env.proposals.waitForResolution(id: second.id) }
        try await Task.sleep(for: .milliseconds(50))
        try await env.proposals.reject(id: second.id)
        #expect(await rejected.value == .rejected)
        // Already resolved: returns at once.
        #expect(await env.proposals.waitForResolution(id: second.id) == .rejected)
    }

    @Test func conflictResumesTheWaiter() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try await makeProposal(env)
        let waiting = Task { await env.proposals.waitForResolution(id: proposal.id) }
        try await Task.sleep(for: .milliseconds(50))
        try env.write("Plan.md", "changed\n")
        await #expect(throws: ProposalError.self) { try await env.proposals.approve(id: proposal.id) }
        #expect(await waiting.value == .conflicted)
    }

    @Test func cancellingTheWaiterLeavesTheProposalPending() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try await makeProposal(env)
        let waiting = Task { await env.proposals.waitForResolution(id: proposal.id) }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        #expect(await waiting.value == .pending)
        #expect(await env.proposals.proposal(id: proposal.id)?.status == .pending)
    }
}
