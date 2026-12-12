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
        var configuration = VaultToolsConfiguration(
            vault: vault.vault, index: vault.index, proposals: proposals, excludedFolders: [])
        // The task views are relative to a fixed day, not to the clock of the machine.
        configuration.clock = { Canary.todayDate }
        configuration.timeZone = TimeZone(identifier: "UTC") ?? .current
        return (vaultTools(configuration), proposals)
    }

    /// A call of the agent, and the text of the public note that its answer must show (nil: refused or nothing to show).
    private struct AgentCall {
        var tool: String
        var input: JSONValue
        var shows: String?

        init(_ tool: String, _ input: JSONValue, shows: String?) {
            self.tool = tool
            self.input = input
            self.shows = shows
        }
    }

    private func run(_ tools: [AgentTool], _ name: String, _ input: JSONValue) async -> (isError: Bool, text: String) {
        guard let tool = tools.first(where: { $0.spec.name == name }) else {
            Issue.record("the agent has no tool \(name)")
            return (true, "no tool \(name)")
        }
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
        // (tool, input, text of the public note that the answer must show; nil = the call is refused or has nothing
        // to show)
        let calls: [AgentCall] = [
            AgentCall("search_notes", ["query": .string(Canary.stem)], shows: nil),
            AgentCall("search_notes", ["query": .string("\"\(Canary.body)\"")], shows: nil),
            AgentCall("search_notes", ["query": "Tajny plan"], shows: nil),
            AgentCall("search_notes", ["query": "Nothing special"], shows: "Public.md"),
            AgentCall("read_note", ["path": "Secret.md.n62lock"], shows: nil),
            AgentCall("read_note", ["path": "Secret.md"], shows: nil),
            AgentCall("read_note", ["path": "Secret.md.n62lock", "start_line": 1, "end_line": 4], shows: nil),
            AgentCall("list_tasks", [:], shows: "public today"),
            AgentCall("list_tasks", ["view": "today"], shows: "public today"),
            AgentCall("list_tasks", ["view": "overdue"], shows: "public overdue"),
            AgentCall("list_tasks", ["view": "upcoming"], shows: "public upcoming"),
            AgentCall("list_tasks", ["view": "in-progress"], shows: "public started"),
            AgentCall("list_tasks", ["view": "no-date"], shows: "public undated"),
            AgentCall("list_tasks", ["view": "done"], shows: "public done"),
            AgentCall("list_tasks", ["view": "tag", "tag": "publictag"], shows: "public tagged"),
            AgentCall("list_tasks", ["view": "tag", "tag": .string(Canary.tag)], shows: nil),
        ]
        for call in calls {
            let (name, input, shows) = (call.tool, call.input, call.shows)
            let answer = await run(tools, name, input)
            #expect(Canary.leaks(in: answer.text).isEmpty, "\(name) \(input): \(answer.text)")
            if let shows {
                #expect(!answer.isError, "\(name) \(input) must work: \(answer.text)")
                #expect(answer.text.contains(shows), "\(name) \(input) must show \(shows): \(answer.text)")
            }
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
        #expect(!create.isError, "a proposal for a plain note is allowed: \(create.text)")
        let proposal = try #require(await proposals.pending.first, "the proposal was recorded")
        await #expect(throws: (any Error).self) { try await proposals.approve(id: proposal.id) }
        #expect(try vault.lockedFile() == before)
        #expect(!vault.folder.exists("Secret.md"))
    }
}
