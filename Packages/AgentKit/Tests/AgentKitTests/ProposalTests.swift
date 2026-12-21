import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("Line diff")
struct LineDiffTests {
    @Test func marksAddedAndRemovedLines() {
        let diff = LineDiff.compute(old: "a\nb\nc\n", new: "a\nB\nc\nd\n")
        #expect(
            diff == [
                DiffLine(kind: .same, text: "a"), DiffLine(kind: .removed, text: "b"),
                DiffLine(kind: .added, text: "B"), DiffLine(kind: .same, text: "c"),
                DiffLine(kind: .added, text: "d"),
            ])
    }

    @Test func newNoteIsAllAdded() {
        #expect(LineDiff.compute(old: "", new: "x\ny\n").map(\.kind) == [.added, .added])
    }

    @Test func identicalTextsHaveNoChanges() {
        #expect(LineDiff.compute(old: "a\nb\n", new: "a\nb\n").allSatisfy { $0.kind == .same })
    }

    @Test func hugeMiddleFallsBackToOneBlock() {
        let old = (0..<3000).map { "old \($0)" }.joined(separator: "\n")
        let new = (0..<3000).map { "new \($0)" }.joined(separator: "\n")
        let diff = LineDiff.compute(old: old, new: new)
        #expect(diff.filter { $0.kind == .removed }.count == 3000)
        #expect(diff.filter { $0.kind == .added }.count == 3000)
    }
}

@Suite("Proposals")
struct ProposalTests {
    @Test func proposeEditWritesAtOnceAndNothingWaitsForApproval() async throws {
        let env = try await Env(files: ["Plan.md": "# Plan\n\nOld line\n"])
        let result = await env.call(
            "propose_edit",
            ["path": "Plan.md", "old_text": "Old line", "new_text": "New line", "summary": "Fix"])

        #expect(!result.isError)
        let proposal = try #require(result.proposal)
        #expect(proposal.status == .applied)
        #expect(proposal.baseText == "# Plan\n\nOld line\n")
        #expect(proposal.proposedText == "# Plan\n\nNew line\n")
        #expect(proposal.diff.contains(DiffLine(kind: .added, text: "New line")))
        #expect(try env.read("Plan.md") == "# Plan\n\nNew line\n")
        #expect(await env.proposals.pending.isEmpty)
    }

    @Test func createNoteWritesAtOnce() async throws {
        let env = try await Env()
        let result = await env.call(
            "create_note", ["path": "Ideas/New.md", "content": "# New\r\ntext", "summary": "A note"])

        #expect(!result.isError)
        #expect(try #require(result.proposal).status == .applied)
        #expect(try env.read("Ideas/New.md").hasSuffix("\n---\n# New\ntext\n"))
        #expect(await env.proposals.pending.isEmpty)
    }

    @Test func aChangeThatCannotBeWrittenIsReportedAndLeavesTheNoteAlone() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n", "Secret/A.md": "x\n"], excluded: ["Secret"])
        let root = env.root
        // The user saves the note between the read of the tool and the write.
        await env.proposals.setBeforeWrite { try? Env.write(root, "Plan.md", "one\ntwo\ntyped meanwhile\n") }
        let edit = await env.call(
            "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"])
        #expect(edit.isError && edit.proposal == nil && edit.text.contains("changed meanwhile"))
        #expect(try env.read("Plan.md") == "one\ntwo\ntyped meanwhile\n")

        await env.proposals.setBeforeWrite { try? Env.write(root, "Race.md", "the other writer\n") }
        let create = await env.call("create_note", ["path": "Race.md", "content": "agent", "summary": "s"])
        #expect(create.isError && create.text.contains("appeared meanwhile"))
        #expect(try env.read("Race.md") == "the other writer\n")

        let hidden = await env.call(
            "propose_edit", ["path": "Secret/A.md", "old_text": "x", "new_text": "y", "summary": "s"])
        #expect(hidden.isError)
        #expect(try env.read("Secret/A.md") == "x\n")
        // Nothing is left waiting.
        #expect(await env.proposals.pending.isEmpty)
    }

    @Test func aLockedNoteIsNeverWrittenByTheTools() async throws {
        let env = try await Env(files: [
            "Sealed.md.n62lock": "N62LOCK 1\n{}\nAAAA\n", "Fake.md": "N62LOCK 1\n{}\nAAAA\n",
        ])
        let create = await env.call("create_note", ["path": "Sealed.md", "content": "agent", "summary": "s"])
        let edit = await env.call(
            "propose_edit", ["path": "Fake.md", "old_text": "AAAA", "new_text": "x", "summary": "s"])
        #expect(create.isError && edit.isError)
        #expect(!env.exists("Sealed.md"))
        #expect(try env.read("Fake.md") == "N62LOCK 1\n{}\nAAAA\n")
    }

    @Test func aCallerCanProposeAChangeItMadeItself() async throws {
        let env = try await Env(files: ["Plan.md": "one\r\ntwo\r\n", "Secret/Note.md": "x\n"], excluded: ["Secret"])
        let base = try await env.proposals.currentText(of: "Plan.md")
        #expect(base == "one\ntwo\n")

        let proposal = try await env.proposals.propose(path: "Plan.md", summary: "S", base: base, proposed: "one\n2")

        #expect(proposal.status == .pending)
        #expect(proposal.proposedText == "one\n2\n")
        #expect(try env.read("Plan.md") == "one\r\ntwo\r\n")
        await #expect(throws: ProposalError.notAllowed("Secret/Note.md")) {
            try await env.proposals.currentText(of: "Secret/Note.md")
        }
        await #expect(throws: ProposalError.notAllowed("Secret/Note.md")) {
            try await env.proposals.propose(path: "Secret/Note.md", summary: "S", base: "x\n", proposed: "y\n")
        }
    }

    @Test func approveWritesAtomicallyThroughTheVault() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"]
            )
            .proposal)

        let applied = try await env.proposals.approve(id: proposal.id)

        #expect(applied.status == .applied)
        #expect(try env.read("Plan.md") == "one\n2\n")
        // No temporary file is left next to the note.
        #expect(try FileManager.default.contentsOfDirectory(atPath: env.root.path).sorted() == [".note62", "Plan.md"])
    }

    @Test func approveWithHandEditedText() async throws {
        let env = try await Env(files: ["Plan.md": "one\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "one", "new_text": "1", "summary": "s"]
            )
            .proposal)
        try await env.proposals.approve(id: proposal.id, editedText: "uno\n")
        #expect(try env.read("Plan.md") == "uno\n")
    }

    @Test func concurrentChangeOfTheFileBlocksTheWrite() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"]
            )
            .proposal)
        try env.write("Plan.md", "one\ntwo\nthree typed by the user\n")

        await #expect(throws: ProposalError.conflict("Plan.md")) { try await env.proposals.approve(id: proposal.id) }

        #expect(try env.read("Plan.md") == "one\ntwo\nthree typed by the user\n")
        #expect(await env.proposals.proposal(id: proposal.id)?.status == .conflicted)
    }

    @Test func deletedFileBlocksTheWrite() async throws {
        let env = try await Env(files: ["Plan.md": "one\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "one", "new_text": "1", "summary": "s"]
            )
            .proposal)
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("Plan.md"))

        await #expect(throws: ProposalError.conflict("Plan.md")) { try await env.proposals.approve(id: proposal.id) }
        #expect(!env.exists("Plan.md"))
    }

    @Test func changeOnlyInLineEndingsIsNotAConflict() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"]
            )
            .proposal)
        try env.write("Plan.md", "one\r\ntwo")
        try await env.proposals.approve(id: proposal.id)
        // The note is saved as it is stored now: with CRLF (issue 252) and one final line ending.
        #expect(try env.read("Plan.md") == "one\r\n2\r\n")
    }

    @Test func aPendingNoteIsWrittenOnlyAfterApproval() async throws {
        let env = try await Env()
        let result = await env.pendingProposal(
            "create_note", ["path": "Ideas/New.md", "content": "# New\r\ntext", "summary": "A note"])
        let proposal = try #require(result.proposal)

        #expect(proposal.kind == .create)
        #expect(!env.exists("Ideas/New.md"))
        try await env.proposals.approve(id: proposal.id)
        #expect(try env.read("Ideas/New.md").hasSuffix("\n---\n# New\ntext\n"))
    }

    @Test func createNoteDoesNotOverwriteANoteThatAppearsDuringTheWrite() async throws {
        let env = try await Env()
        let proposal = try #require(
            await env.pendingProposal("create_note", ["path": "Race.md", "content": "agent", "summary": "s"]).proposal)
        let root = env.root
        // A competing writer gets in after the checks, before the note is published.
        await env.proposals.setBeforeWrite { try? Env.write(root, "Race.md", "the other writer\n") }

        await #expect(throws: ProposalError.conflict("Race.md")) { try await env.proposals.approve(id: proposal.id) }
        #expect(try env.read("Race.md") == "the other writer\n")
        #expect(await env.proposals.proposal(id: proposal.id)?.status == .conflicted)
    }

    @Test func editDoesNotOverwriteAChangeMadeBetweenTheCheckAndTheWrite() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"]
            )
            .proposal)
        let root = env.root
        // The user saves the note after the approval was checked, before the replacement.
        await env.proposals.setBeforeWrite { try? Env.write(root, "Plan.md", "one\ntwo\ntyped meanwhile\n") }

        await #expect(throws: ProposalError.conflict("Plan.md")) { try await env.proposals.approve(id: proposal.id) }

        #expect(try env.read("Plan.md") == "one\ntwo\ntyped meanwhile\n")
        #expect(await env.proposals.proposal(id: proposal.id)?.status == .conflicted)
        #expect(try FileManager.default.contentsOfDirectory(atPath: env.root.path).sorted() == [".note62", "Plan.md"])
    }

    @Test func editOfANoteDeletedBetweenTheCheckAndTheWriteIsAConflict() async throws {
        let env = try await Env(files: ["Plan.md": "one\ntwo\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Plan.md", "old_text": "two", "new_text": "2", "summary": "s"]
            )
            .proposal)
        let root = env.root
        await env.proposals.setBeforeWrite {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("Plan.md"))
        }

        await #expect(throws: ProposalError.conflict("Plan.md")) { try await env.proposals.approve(id: proposal.id) }

        #expect(await env.proposals.proposal(id: proposal.id)?.status == .conflicted)
    }

    @Test func createNoteIsNotPublishedOverALockedNoteOfThatName() async throws {
        let env = try await Env(files: ["Sealed.md.n62lock": "N62LOCK 1\n{}\nAAAA\n"])
        let proposal = try #require(
            await env.pendingProposal("create_note", ["path": "Sealed.md", "content": "agent", "summary": "s"]).proposal
        )
        await #expect(throws: ProposalError.conflict("Sealed.md")) { try await env.proposals.approve(id: proposal.id) }
        #expect(!env.exists("Sealed.md"))
    }

    @Test func createNoteDoesNotOverwriteANoteThatAppearedMeanwhile() async throws {
        let env = try await Env()
        let proposal = try #require(
            await env.pendingProposal("create_note", ["path": "New.md", "content": "agent", "summary": "s"]).proposal)
        try env.write("New.md", "the user wrote this first\n")

        await #expect(throws: ProposalError.conflict("New.md")) { try await env.proposals.approve(id: proposal.id) }
        #expect(try env.read("New.md") == "the user wrote this first\n")
    }

    @Test func rejectedAndAppliedProposalsCannotBeResolvedAgain() async throws {
        let env = try await Env(files: ["A.md": "x\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "A.md", "old_text": "x", "new_text": "y", "summary": "s"]
            ).proposal)
        try await env.proposals.reject(id: proposal.id)

        await #expect(throws: ProposalError.alreadyResolved) { try await env.proposals.approve(id: proposal.id) }
        await #expect(throws: ProposalError.unknownProposal) { try await env.proposals.reject(id: UUID()) }
        #expect(try env.read("A.md") == "x\n")
    }

    @Test func noteLockedAfterTheProposalIsNotWritten() async throws {
        let env = try await Env(files: ["A.md": "x\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "A.md", "old_text": "x", "new_text": "y", "summary": "s"]
            ).proposal)
        // The note becomes locked: the plain file is replaced by the locked one.
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("A.md"))
        try env.write("A.md.n62lock", "N62LOCK 1\n{}\nAAAA\n")

        await #expect(throws: ProposalError.conflict("A.md")) { try await env.proposals.approve(id: proposal.id) }
        #expect(!env.exists("A.md"))
    }

    @Test func proposalForAnExcludedFolderIsNotApplied() async throws {
        let env = try await Env(files: ["Public/A.md": "x\n"])
        let proposal = try #require(
            await env.pendingProposal(
                "propose_edit", ["path": "Public/A.md", "old_text": "x", "new_text": "y", "summary": "s"]
            )
            .proposal)
        // The same store, but the user has excluded the folder in the meantime.
        let stricter = ProposalStore(vault: env.vault, excludedFolders: ["Public"])
        let copied = await stricter.add(
            kind: .edit, path: "Public/A.md", summary: "s", base: proposal.baseText, proposed: proposal.proposedText)
        await #expect(throws: ProposalError.notAllowed("Public/A.md")) { try await stricter.approve(id: copied.id) }
        #expect(try env.read("Public/A.md") == "x\n")
    }

    @Test func proposeEditNeedsExactlyOneMatch() async throws {
        let env = try await Env(files: ["A.md": "same\nsame\nother\n"])
        let twice = await env.call(
            "propose_edit", ["path": "A.md", "old_text": "same", "new_text": "x", "summary": "s"])
        let none = await env.call(
            "propose_edit", ["path": "A.md", "old_text": "nope", "new_text": "x", "summary": "s"])
        let unchanged = await env.call(
            "propose_edit", ["path": "A.md", "old_text": "other", "new_text": "other", "summary": "s"])

        #expect(twice.isError && twice.text.contains("more than once"))
        #expect(none.isError && none.text.contains("not found"))
        #expect(unchanged.isError)
        #expect(await env.proposals.proposals.isEmpty)
    }

    @Test func createNoteRefusesExistingHiddenLockedAndNonMarkdownPaths() async throws {
        let env = try await Env(
            files: ["Exists.md": "x\n", "Secret/Private.md": "y\n", ".git/config.md": "z\n"], excluded: ["Secret"])
        for path in ["Exists.md", "Secret/New.md", "Locked.md.n62lock", "image.png", "../Outside.md", ".note62/x.md"] {
            let result = await env.call("create_note", ["path": .string(path), "content": "c", "summary": "s"])
            #expect(result.isError, "\(path) should be refused")
        }
        #expect(await env.proposals.proposals.isEmpty)
    }
}
