import Foundation
import Testing
import VaultKit

@testable import AgentKit
@testable import SharedUI

/// An ACP agent that writes with its own tools: what the permission level refuses, how the agent is restricted, and
/// the diff and the way back for what it changes anyway (docs/08, "Zápis mimo Note62"). The agent is a script.
@MainActor
@Suite struct AgentPanelACPSafetyTests {
    private let base = AgentPanelACPTests()
    private let reject = ScriptedACPAgent.Choice("no", "Reject", "reject_once")
    private let allow = ScriptedACPAgent.Choice("yes", "Allow", "allow_once")

    private func notices(_ panel: AgentPanelModel) -> [AgentNotice] {
        panel.entries.compactMap { if case .notice(let notice) = $0.kind { notice } else { nil } }
    }

    private func cards(_ panel: AgentPanelModel) -> [AgentPermissionCard] {
        panel.entries.compactMap { if case .permission(let card) = $0.kind { card } else { nil } }
    }

    private func changes(_ panel: AgentPanelModel) -> [AgentFileChange] {
        panel.entries.compactMap { if case .fileChange(let change) = $0.kind { change } else { nil } }
    }

    private func modes(current: String, _ ids: [String]) -> JSONValue {
        [
            "currentModeId": .string(current),
            "availableModes": .array(ids.map { ["id": .string($0), "name": .string($0)] }),
        ]
    }

    // MARK: Permission requests

    @Test func atDraftsAnOwnToolThatWritesIsRefusedBeforeThePersonSeesACard() async throws {
        let setup = try await base.setup(
            [[.permission(title: "Edit Garden.md", options: [allow, reject], kind: "edit")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Edit it"))
        #expect(setup.agent.outcomes == ["permission:no"])
        #expect(cards(setup.panel).isEmpty)
        #expect(notices(setup.panel) == [.agentWriteRefused(.write)])
    }

    @Test func aShellThatWritesIsRefusedAtReadAndDrafts() async throws {
        for level in [AgentPermissionLevel.read, .drafts] {
            let setup = try await base.setup(
                [
                    [
                        .permission(
                            title: "echo x > Garden.md", options: [allow, reject], kind: "execute",
                            rawInput: ["command": "echo x > Garden.md"])
                    ]
                ], permission: level)
            defer { base.finish(setup) }
            #expect(await base.ask(setup, "Do it"))
            #expect(setup.agent.outcomes == ["permission:no"], "\(level)")
            #expect(cards(setup.panel).isEmpty)
        }
    }

    @Test func aReadIsStillAskedAtDrafts() async throws {
        let setup = try await base.setup(
            [
                [
                    .permission(
                        title: "cat Garden.md", options: [allow, reject], kind: "execute",
                        rawInput: ["command": "cat Garden.md"])
                ]
            ], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Read it", wait: false))
        #expect(await eventually { !cards(setup.panel).isEmpty })
        setup.panel.answerPermission(try #require(cards(setup.panel).first).id, option: "yes")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.agent.outcomes == ["permission:yes"])
    }

    @Test func atWriteTheOwnToolIsLeftToThePerson() async throws {
        let setup = try await base.setup(
            [
                [
                    .permission(
                        title: "Edit Garden.md", options: [allow, reject], kind: "edit",
                        rawInput: ["file_path": "Garden.md"])
                ]
            ],
            permission: .write)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Edit it", wait: false))
        #expect(await eventually { !cards(setup.panel).isEmpty })
        setup.panel.answerPermission(try #require(cards(setup.panel).first).id, option: "no")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.agent.outcomes == ["permission:no"])
    }

    @Test func aProposalOfTheAgentStillNeedsTheApprovalAtDrafts() async throws {
        let setup = try await base.setup(
            [[.write(path: "Garden.md", content: "# Garden\n\nnew\n")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Rewrite", wait: false))
        #expect(
            await eventually { setup.panel.entries.contains { if case .proposal = $0.kind { true } else { false } } })
        let text = try String(contentsOf: setup.folder.url.appendingPathComponent("Garden.md"), encoding: .utf8)
        #expect(text == "# Garden\n\n- [ ] Water the plants\n- [ ] Buy seeds\n")
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
    }

    // MARK: Modes

    @Test func theAgentIsAskedForAModeThatDoesNotWrite() async throws {
        let available = modes(current: "acceptEdits", ["default", "acceptEdits", "plan"])
        for (level, expected) in [(AgentPermissionLevel.read, "plan"), (.drafts, "default"), (.write, "default")] {
            let setup = try await base.setup([[.text("ok")]], permission: level, modes: available)
            defer { base.finish(setup) }
            #expect(await base.ask(setup, "Hello"))
            #expect(setup.agent.outcomes.contains("mode:\(expected)"), "\(level)")
            #expect(notices(setup.panel).isEmpty)
        }
    }

    @Test func anAgentThatCannotBeRestrictedIsReportedInTheConversation() async throws {
        let setup = try await base.setup(
            [[.text("ok")]], permission: .drafts, modes: modes(current: "yolo", ["yolo", "auto"]))
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Hello"))
        #expect(notices(setup.panel) == [.agentNotRestricted("Fake Agent")])
        #expect(!setup.agent.outcomes.contains { $0.hasPrefix("mode:") })
    }

    @Test func changingTheLevelStartsANewConversation() async throws {
        let setup = try await base.setup([[.text("one")], [.text("two")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Hello"))
        setup.settings.setPermission(.write)
        #expect(await eventually { notices(setup.panel).contains(.permissionChanged) })
    }

    // MARK: What the agent changed on its own

    @Test func aNoteChangedWithTheOwnToolsComesWithTheDiffAndCanBeUndone() async throws {
        let setup = try await base.setup(
            [[.ownWrite(path: "Garden.md", content: "# Garden\n\nreplaced\n")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Go"))
        #expect(await eventually { !changes(setup.panel).isEmpty })
        let change = try #require(changes(setup.panel).first)
        #expect(change.path == "Garden.md")
        #expect(change.kind == .modified)
        #expect(change.state == .pending)
        #expect(change.diff.contains { $0.kind == .added && $0.text == "replaced" })
        #expect(change.diff.contains { $0.kind == .removed && $0.text == "- [ ] Buy seeds" })

        await setup.panel.undoChange(path: "Garden.md")
        #expect(changes(setup.panel).first?.state == .undone)
        let text = try String(contentsOf: setup.folder.url.appendingPathComponent("Garden.md"), encoding: .utf8)
        #expect(text == "# Garden\n\n- [ ] Water the plants\n- [ ] Buy seeds\n")
    }

    @Test func aSecondClickOnTheUndoOfTheSameCardDoesNothing() async throws {
        let setup = try await base.setup(
            [[.ownWrite(path: "Garden.md", content: "# Garden\n\nreplaced\n")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Go"))
        #expect(await eventually { !changes(setup.panel).isEmpty })
        let panel = setup.panel
        let first = Task { await panel.undoChange(path: "Garden.md") }
        let second = Task { await panel.undoChange(path: "Garden.md") }
        await first.value
        await second.value
        #expect(changes(panel).first?.state == .undone)
    }

    @Test func theDiffOfANoteLockedMeanwhileIsNotShown() async throws {
        let setup = try await base.setup([[.text("Hi")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Go"))
        let change = ACPFileChange(path: "Garden.md", kind: .modified, before: "a\n", after: "b\n")
        let locked = setup.folder.url.appendingPathComponent("Garden.md" + Vault.lockedSuffix)
        try Data("N62LOCK 1\nx\n".utf8).write(to: locked)
        setup.panel.noteSettledChanges([change])
        #expect(changes(setup.panel).isEmpty)
        try FileManager.default.removeItem(at: locked)
        setup.panel.noteSettledChanges([change])
        #expect(changes(setup.panel).count == 1)
    }

    @Test func theResultOfAnUndoDoesNotLandInAnotherConversation() async throws {
        let setup = try await base.setup(
            [[.ownWrite(path: "Garden.md", content: "# Garden\n\nreplaced\n")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Go"))
        #expect(await eventually { !changes(setup.panel).isEmpty })
        let panel = setup.panel
        let undo = Task { await panel.undoChange(path: "Garden.md") }
        await Task.yield()
        // Another conversation is on screen with a card of the same note before the undo is done.
        panel.resetConversation(notice: nil)
        panel.entries = [
            AgentChatEntry(
                id: 1, kind: .fileChange(AgentFileChange(path: "Garden.md", kind: .modified, diff: [], state: .pending))
            )
        ]
        await undo.value
        #expect(changes(panel).first?.state == .pending)
    }

    @Test func aNoteTheUserEditedMeanwhileIsNotUndone() async throws {
        let setup = try await base.setup(
            [[.ownWrite(path: "Garden.md", content: "agent\n")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Go"))
        #expect(await eventually { !changes(setup.panel).isEmpty })
        try Data("the user\n".utf8).write(to: setup.folder.url.appendingPathComponent("Garden.md"))

        await setup.panel.undoChange(path: "Garden.md")
        #expect(changes(setup.panel).first?.state == .conflict)
        let text = try String(contentsOf: setup.folder.url.appendingPathComponent("Garden.md"), encoding: .utf8)
        #expect(text == "the user\n")
    }

    @Test func aNewNoteCreatedWithTheOwnToolsGoesToTheTrashOnUndo() async throws {
        let setup = try await base.setup([[.ownWrite(path: "Made.md", content: "new\n")]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Go"))
        #expect(await eventually { !changes(setup.panel).isEmpty })
        #expect(changes(setup.panel).first?.kind == .created)
        await setup.panel.undoChange(path: "Made.md")
        #expect(changes(setup.panel).first?.state == .undone)
        #expect(!FileManager.default.fileExists(atPath: setup.folder.url.appendingPathComponent("Made.md").path))
    }
}

/// The commands the launcher was asked to start.
final class Launches: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ACPAgentCommand] = []
    var commands: [ACPAgentCommand] { lock.withLock { items } }
    func record(_ command: ACPAgentCommand) { lock.withLock { items.append(command) } }
}

@MainActor
@Suite struct AgentFileChangeCardTests {
    private let base = AgentPanelACPTests()

    @Test func theSavedFormHasNoTextOfTheNote() throws {
        let change = AgentFileChange(path: "Garden.md", kind: .modified, diff: [])
        let data = try JSONEncoder().encode(change.record)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("diff") && !json.contains("before") && !json.contains("after"))
        let back = try #require(
            AgentFileChange(record: try JSONDecoder().decode(AgentFileChange.Record.self, from: data)))
        #expect(back.path == "Garden.md" && back.kind == .modified)
        #expect(back.diff.isEmpty)
        // Nothing can be undone from the history: a change that was waiting for the undo comes back expired.
        #expect(back.state == .expired && !back.canUndo)
    }

    @Test func aNewTurnTakesTheUndoFromTheEarlierCards() async throws {
        let setup = try await base.setup([[]], permission: .drafts)
        defer { base.finish(setup) }
        setup.panel.append(.fileChange(AgentFileChange(path: "A.md", kind: .modified, diff: [])))
        setup.panel.append(.fileChange(AgentFileChange(path: "B.md", kind: .created, diff: [], state: .undone)))
        setup.panel.expireChangeCards()
        let states = setup.panel.entries.compactMap { entry -> AgentFileChange.State? in
            if case .fileChange(let change) = entry.kind { change.state } else { nil }
        }
        #expect(states == [.expired, .undone])
    }

    @Test func theLevelsBelowWriteTakeTheFileToolsAwayFromTheAgent() {
        #expect(AgentPermissionLevel.write.disallowedAgentTools.isEmpty)
        for level in [AgentPermissionLevel.read, .drafts] {
            #expect(level.disallowedAgentTools.contains("Edit") && level.disallowedAgentTools.contains("Write"))
        }
    }

    @Test func theCardOfARequestShowsTheCommandNotOnlyTheTitle() throws {
        let call = try #require(
            ACPToolCall(
                json: [
                    "toolCallId": "c", "title": "Run a command", "kind": "execute",
                    "rawInput": ["command": "git commit -m x"],
                ]))
        #expect(AgentPanelModel.permissionDetail(call) == "git commit -m x")
        let edit = try #require(
            ACPToolCall(
                json: ["toolCallId": "c", "title": "Edit", "kind": "edit", "locations": [["path": "/v/Plan.md"]]]))
        #expect(AgentPanelModel.permissionDetail(edit) == "/v/Plan.md")
    }

    @Test func anAgentThatLeavesItsModeAgainAndAgainIsToldOnceInARow() async throws {
        let setup = try await base.setup([[]], permission: .drafts)
        defer { base.finish(setup) }
        for _ in 0..<5 { setup.panel.noteModeLeft(restored: true) }
        setup.panel.noteModeLeft(restored: false)
        let notices = setup.panel.entries.compactMap { entry -> AgentNotice? in
            if case .notice(let notice) = entry.kind { notice } else { nil }
        }
        #expect(notices == [.agentModeLeft(restored: true), .agentModeLeft(restored: false)])
    }

    @Test func aConversationThatEndsDropsWhatWasKeptForTheUndo() async throws {
        let setup = try await base.setup([[]], permission: .drafts)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Hello"))
        #expect(setup.panel.acp.changeClient != nil)
        setup.panel.endACPConversation()
        #expect(setup.panel.acp.changeClient == nil)
    }
}
