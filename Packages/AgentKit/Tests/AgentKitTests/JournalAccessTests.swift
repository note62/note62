import Foundation
import Testing
import VaultKit

@testable import AgentKit

/// A journal closed to agents is like an excluded folder for the agent of the panel (ADR 0015).
@Suite struct JournalAccessTests {
    private static let entry = "Trip/2026-12-29.md"

    private func vault(agents: Bool = false) async throws -> Env {
        let env = try await Env(files: [
            Self.entry: "# Entry\n\nneedle in the journal\n", "Notes/Plan.md": "# Plan\n\nneedle in a note\n",
        ])
        try JournalStore(vault: env.vault).create(JournalSettings(path: "Trip", agents: agents), forbidding: [])
        return env
    }

    @Test func theToolsDoNotSeeAClosedJournal() async throws {
        let env = try await vault()
        let search = await env.call("search_notes", ["query": "needle"])
        #expect(search.text.contains("Notes/Plan.md") && !search.text.contains("Trip"))
        let read = await env.call("read_note", ["path": .string(Self.entry)])
        #expect(read.isError && read.text == "Note not found: \(Self.entry)")
        let edit = await env.call(
            "propose_edit",
            ["path": .string(Self.entry), "old_text": "needle", "new_text": "changed", "summary": "s"])
        #expect(edit.isError)
        let create = await env.call(
            "create_note", ["path": "trip/2026-12-30.md", "content": "x", "summary": "s"])
        #expect(create.isError)
        #expect(!env.exists("Trip/2026-12-30.md"))
        #expect(try env.read(Self.entry).contains("needle"))
    }

    @Test func anAttachedNoteAndAFileOfAClosedJournalAreRefused() async throws {
        let env = try await vault()
        let access = AgentNoteAccess(vault: env.vault)
        #expect(!access.canUseNow(Self.entry))
        #expect(access.isHidden("Trip/attachments/photo.png"))
        #expect(access.isHidden("Trip", isDirectory: true))
        #expect(access.closedJournals == ["Trip"])
        #expect(access.canUseNow("Notes/Plan.md"))
        // Parts of the app that hand nothing to an agent only ask what a plain note is.
        #expect(AgentNoteAccess(vault: env.vault, closesJournals: false).canUseNow(Self.entry))
    }

    @Test func aProposalForAJournalClosedMeanwhileIsNotWritten() async throws {
        let env = try await vault(agents: true)
        let waiting = await env.pendingProposal(
            "propose_edit",
            ["path": .string(Self.entry), "old_text": "needle", "new_text": "changed", "summary": "s"])
        let proposal = try #require(waiting.proposal)
        try JournalStore(vault: env.vault).save(JournalSettings(path: "Trip", agents: false))
        await #expect(throws: (any Error).self) { try await env.proposals.approve(id: proposal.id) }
        #expect(try env.read(Self.entry).contains("needle"))
    }

    @Test func aJournalWithTheSwitchOnIsReadUntilItIsProtected() async throws {
        let env = try await vault(agents: true)
        #expect(await env.call("read_note", ["path": .string(Self.entry)]).text.contains("needle in the journal"))
        try env.write(".note62/locked-folders/a.json", #"{"version":1,"path":"Trip"}"#)
        #expect(await env.call("read_note", ["path": .string(Self.entry)]).isError)
    }

    @Test func aMarkThatCannotBeReadStopsEveryToolWithTheReason() async throws {
        let env = try await vault()
        try env.write(".note62/journals/damaged.json", "damaged")
        for (name, input) in [
            ("search_notes", ["query": "needle"]), ("read_note", ["path": "Notes/Plan.md"]), ("list_tasks", [:]),
        ] as [(String, JSONValue)] {
            let result = await env.call(name, input)
            #expect(result.isError && result.text == JournalAgentAccess.unreadableMessage)
        }
        #expect(!AgentNoteAccess(vault: env.vault).canUse("Notes/Plan.md"))
    }
}
