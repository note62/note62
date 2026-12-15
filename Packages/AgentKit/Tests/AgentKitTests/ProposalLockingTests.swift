import Foundation
import Testing
import VaultKit

@testable import AgentKit

/// Docs/16: a proposal is never applied to a note that is being locked (encrypted in place).
@Suite("Proposals and locking")
struct ProposalLockingTests {
    private func proposal(_ env: Env) async throws -> EditProposal {
        try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"]
            )
            .proposal)
    }

    @Test func approveIsRefusedWhileTheNoteIsBeingLocked() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try await proposal(env)
        env.vault.lockGate.begin(["Plan.md"])
        await #expect(throws: ProposalError.vault(.noteBeingLocked("Plan.md"))) {
            try await env.proposals.approve(id: proposal.id)
        }
        #expect(try env.read("Plan.md") == "one\ntwo\n")
        // Nothing was decided: the proposal can be approved when the locking is over.
        #expect(await env.proposals.proposal(id: proposal.id)?.status == .pending)
        env.vault.lockGate.end(["Plan.md"])
        _ = try await env.proposals.approve(id: proposal.id)
        #expect(try env.read("Plan.md") == "one\n2\n")
    }

    @Test func theLockingThatBeginsRightBeforeTheWriteIsRefusedToo() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try await proposal(env)
        // The check in front of the write passed; the locking begins before the write itself.
        let vault = env.vault
        await env.proposals.setBeforeWrite { vault.lockGate.begin(["Plan.md"]) }
        await #expect(throws: ProposalError.vault(.noteBeingLocked("Plan.md"))) {
            try await env.proposals.approve(id: proposal.id)
        }
        #expect(try env.read("Plan.md") == "one\ntwo\n")
        vault.lockGate.end(["Plan.md"])
    }
}
