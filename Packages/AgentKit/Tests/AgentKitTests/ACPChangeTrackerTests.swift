import Foundation
import Testing
import VaultKit

@testable import AgentKit

/// Runs one turn of a fake agent: `act` changes the vault while the turn is open, then the agent ends the turn.
func turn(_ rig: ACPHarness, _ session: String, act: () async throws -> Void) async throws {
    let running = Task { try await rig.client.prompt(session: session, [.text("work")]) }
    await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count >= 1 }
    let promptID = try #require(await rig.agent.requests("session/prompt").last?["id"])
    try await act()
    await rig.agent.reply(promptID, ["stopReason": "end_turn"])
    _ = try await running.value
}

private let files = [
    "Plan.md": "one\ntwo\n",
    "Notes/Idea.md": "idea\n",
    "Personal/Diary.md": "private\n",
    "Secret.md.n62lock": "N62LOCK 1\nciphertext\n",
]

@Suite("ACP changes outside the protocol: diff and undo")
struct ACPChangeTrackerTests {
    private func rig(_ extra: [String: String] = [:], excluded: [String] = ["Personal"]) async throws -> ACPHarness {
        try await ACPHarness.make(files: files.merging(extra) { $1 }, excluded: excluded)
    }

    @Test func aModifiedNoteComesWithTheDiffAndIsUndone() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Plan.md", "one\nthree\n") }

        let settled = await rig.log.settledChanges()
        #expect(settled.count == 1)
        let change = try #require(settled.first?.first)
        #expect(change.path == "Plan.md")
        #expect(change.kind == .modified)
        #expect(change.before == "one\ntwo\n")
        #expect(change.after == "one\nthree\n")
        #expect(change.diff.contains(DiffLine(kind: .removed, text: "two")))
        #expect(change.diff.contains(DiffLine(kind: .added, text: "three")))
        #expect(await rig.log.turnEnds() == [.endTurn])

        try await rig.client.revert(path: "Plan.md")
        let text = try rig.env.read("Plan.md")
        #expect(text == "one\ntwo\n")
        #expect(await rig.client.settledChanges.isEmpty)
        await rig.client.shutdown()
    }

    @Test func aCreatedNoteGoesToTheTrashOnUndo() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Notes/New.md", "made by the agent\n") }

        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.kind == .created)
        #expect(change.before == nil)
        try await rig.client.revert(path: "Notes/New.md")
        #expect(!rig.env.exists("Notes/New.md"))
        #expect(rig.env.exists(".trash/Notes/New.md"))
        await rig.client.shutdown()
    }

    @Test func aDeletedNoteIsRestored() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try FileManager.default.removeItem(at: rig.env.root.appendingPathComponent("Plan.md"))
        }

        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.kind == .deleted)
        #expect(change.after == nil)
        try await rig.client.revert(path: "Plan.md")
        let text = try rig.env.read("Plan.md")
        #expect(text == "one\ntwo\n")
        await rig.client.shutdown()
    }

    @Test func undoNeverOverwritesALaterEditOfTheUser() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Plan.md", "agent\n") }
        try rig.env.write("Plan.md", "the user went on\n")

        await #expect(throws: ACPRevertError.self) { try await rig.client.revert(path: "Plan.md") }
        let text = try rig.env.read("Plan.md")
        #expect(text == "the user went on\n")
        await rig.client.shutdown()
    }

    @Test func aCreatedNoteThatTheUserEditedIsNotTrashed() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("New.md", "agent\n") }
        try rig.env.write("New.md", "agent and the user\n")

        await #expect(throws: ACPRevertError.self) { try await rig.client.revert(path: "New.md") }
        #expect(rig.env.exists("New.md"))
        await rig.client.shutdown()
    }

    @Test func anApprovedProposalIsNotAChangeOutsideTheProtocol() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            let write = Task { await writeRequest(rig, rig.path("Plan.md"), "approved\n") }
            await eventually("proposal") { await rig.log.proposals().count == 1 }
            let proposal = try #require(await rig.log.proposals().first)
            try await rig.env.proposals.approve(id: proposal.id)
            _ = await write.value
        }
        #expect(await rig.log.settledChanges().isEmpty)
        await rig.client.shutdown()
    }

    @Test func nothingIsToldWhenNothingChanged() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {}
        #expect(await rig.log.settledChanges().isEmpty)
        await rig.client.shutdown()
    }

    // MARK: What must never show up

    @Test func lockedNotesExcludedFoldersAndTheIndexFolderAreNotTracked() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try rig.env.write("Secret.md.n62lock", "N62LOCK 1\nother\n")
            try rig.env.write("Personal/Diary.md", "changed\n")
            try rig.env.write("Personal/New.md", "new\n")
            try rig.env.write(".note62/leak.md", "internal\n")
            try rig.env.write(".trash/old.md", "bin\n")
        }
        #expect(await rig.log.settledChanges().isEmpty)
        #expect(await rig.client.settledChanges.isEmpty)
        await rig.client.shutdown()
    }

    @Test func anExcludedFolderSpelledInAnotherCaseIsNotTracked() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("personal/Other.md", "x\n") }
        for change in await rig.log.settledChanges().flatMap({ $0 }) {
            #expect(!change.path.lowercased().hasPrefix("personal/"))
        }
        await rig.client.shutdown()
    }

    @Test func aLinkToAFileOutsideTheVaultIsNeverReadOrWritten() async throws {
        let rig = try await rig()
        let outside = rig.env.base.appendingPathComponent("outside.md")
        try Data("outside secret\n".utf8).write(to: outside)
        let session = try await rig.openSession()
        try await turn(rig, session) {
            let plan = rig.env.root.appendingPathComponent("Plan.md")
            try FileManager.default.removeItem(at: plan)
            try FileManager.default.createSymbolicLink(at: plan, withDestinationURL: outside)
            try FileManager.default.createSymbolicLink(
                at: rig.env.root.appendingPathComponent("Notes/Link.md"), withDestinationURL: outside)
        }
        let changes = await rig.log.settledChanges().flatMap { $0 }
        #expect(!changes.contains { ($0.before ?? "").contains("outside secret") })
        #expect(!changes.contains { ($0.after ?? "").contains("outside secret") })
        #expect(!changes.contains { $0.path == "Notes/Link.md" })

        // The note was replaced by a link: undoing must not write through it.
        await #expect(throws: ACPRevertError.self) { try await rig.client.revert(path: "Plan.md") }
        let untouched = try String(contentsOf: outside, encoding: .utf8)
        #expect(untouched == "outside secret\n")
        await rig.client.shutdown()
    }

    @Test func undoRefusesAPathThatWasNeverReported() async throws {
        let rig = try await rig()
        _ = try await rig.openSession()
        for path in ["../outside.md", "Secret.md", "Personal/Diary.md", ".note62/x.md", "/etc/hosts", "Plan.md"] {
            await #expect(throws: ACPRevertError.self) { try await rig.client.revert(path: path) }
        }
        await rig.client.shutdown()
    }

    // MARK: Limits

    @Test func aNoteTooLargeToKeepIsReportedWithoutADiff() async throws {
        // A small limit instead of a big file: indexing a megabyte of text would take seconds.
        let big = String(repeating: "x\n", count: 200)
        let rig = try await rig(["Big.md": big])
        await rig.client.setChangeLimits(maxNoteBytes: 100)
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Big.md", big + "more\n") }
        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.path == "Big.md")
        #expect(change.kind == .changed)
        #expect(change.before == nil && change.after == nil)
        #expect(!change.isRevertible)
        await #expect(throws: ACPRevertError.self) { try await rig.client.revert(path: "Big.md") }
        await rig.client.shutdown()
    }

    @Test func aVaultTooBigToTrackDoesNotClaimThatANoteWasCreated() async throws {
        let rig = try await rig()
        await rig.client.setChangeLimits(maxNotes: 1)
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Zzz.md", "new\n") }
        let change = try #require(await rig.log.settledChanges().first?.first { $0.path == "Zzz.md" })
        #expect(change.kind == .changed)
        #expect(!change.isRevertible)
        await rig.client.shutdown()
    }

    @Test func aNameInAnotherUnicodeFormIsUndoneAsTheScanSpellsIt() async throws {
        let decomposed = "Cafe\u{301}.md"
        let rig = try await rig([decomposed: "before\n"])
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write(decomposed, "after\n") }
        let change = try #require(await rig.log.settledChanges().first?.first)
        try await rig.client.revert(path: change.path)
        let text = try rig.env.read(decomposed)
        #expect(text == "before\n")
        await rig.client.shutdown()
    }
}
