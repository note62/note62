import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What the agent of the app can be made to read, search or propose in a locked note (docs/16, docs/08): its
/// content never; a proposal for it is never made, so nothing can be approved into it.
@MainActor
@Suite struct LockedNoteAgentExposureTests {
    private func tools(_ vault: ExposedVault) -> (tools: [AgentTool], proposals: ProposalStore) {
        let proposals = ProposalStore(vault: vault.vault, excludedFolders: [])
        let configuration = VaultToolsConfiguration(
            vault: vault.vault, index: vault.index, proposals: proposals, excludedFolders: [])
        return (vaultTools(configuration), proposals)
    }

    private func run(_ tools: [AgentTool], _ name: String, _ input: JSONValue) async -> (isError: Bool, text: String) {
        guard let tool = tools.first(where: { $0.spec.name == name }) else { return (true, "no tool \(name)") }
        do {
            return (false, try await tool.run(input).text)
        } catch let error as ToolError {
            return (true, error.message)
        } catch {
            return (true, "\(error)")
        }
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func theAgentCannotReadSearchOrListAnythingOfALockedNote(unlocked: Bool) async throws {
        let vault = try await ExposedVault(unlocked: unlocked)
        defer { vault.stop() }
        let (tools, _) = tools(vault)
        let calls: [(String, JSONValue)] = [
            ("search_notes", ["query": .string(Canary.stem)]),
            ("search_notes", ["query": .string("\"\(Canary.body)\"")]),
            ("search_notes", ["query": "Tajny plan"]),
            ("read_note", ["path": "Secret.md.n62lock"]),
            ("read_note", ["path": "Secret.md"]),
            ("read_note", ["path": "Secret.md.n62lock", "start_line": 1, "end_line": 4]),
            ("list_tasks", [:]),
            ("list_tasks", ["view": "upcoming"]),
            ("list_tasks", ["view": "no_date"]),
        ]
        for (name, input) in calls {
            let answer = await run(tools, name, input)
            #expect(Canary.leaks(in: answer.text).isEmpty, "\(name) \(input): \(answer.text)")
        }
        #expect(await run(tools, "read_note", ["path": "Secret.md.n62lock"]).isError)
        #expect(await run(tools, "read_note", ["path": "Secret.md"]).isError)
        // The tools still work for what is not locked (an empty answer would prove nothing).
        let publicNote = await run(tools, "read_note", ["path": "Public.md"])
        #expect(!publicNote.isError && publicNote.text.contains("Nothing special"))
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func theAgentCannotProposeAChangeOfALockedNoteOrACreationUnderItsName(unlocked: Bool) async throws {
        let vault = try await ExposedVault(unlocked: unlocked)
        defer { vault.stop() }
        let (tools, proposals) = tools(vault)
        let before = try vault.lockedFile()

        for path in ["Secret.md.n62lock", "Secret.md"] {
            let edit = await run(
                tools, "propose_edit",
                ["path": .string(path), "old_text": .string(Canary.body), "new_text": "x", "summary": "s"])
            #expect(edit.isError, "propose_edit \(path): \(edit.text)")
            #expect(Canary.leaks(in: edit.text).isEmpty)
        }
        #expect(
            await run(tools, "create_note", ["path": "Secret.md.n62lock", "content": "# T\n", "summary": "s"]).isError)
        #expect(await proposals.pending.isEmpty, "nothing was recorded for the user to approve")

        // A new plain note under the name of the locked one may be proposed (nothing reveals that it exists), but
        // approving it writes nothing: the locked twin keeps the name.
        let create = await run(tools, "create_note", ["path": "Secret.md", "content": "# T\n", "summary": "s"])
        if !create.isError, let proposal = await proposals.pending.first {
            await #expect(throws: (any Error).self) { try await proposals.approve(id: proposal.id) }
        }
        #expect(try vault.lockedFile() == before)
        #expect(!vault.folder.exists("Secret.md"))
    }
}
