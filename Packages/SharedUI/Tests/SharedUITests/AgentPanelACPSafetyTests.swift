import Foundation
import Testing
import VaultKit

@testable import AgentKit
@testable import SharedUI

/// An ACP agent with full access or at "Ask": how its permission requests and its files are served, and the diff and the
/// way back for what it changes (docs/08, "Plný přístup", "Zápis mimo Note62"). The agent is a script.
@MainActor
@Suite struct AgentPanelACPSafetyTests {
    private let base = AgentPanelACPTests()
    private let reject = ScriptedACPAgent.Choice("no", "Reject", "reject_once")
    private let allow = ScriptedACPAgent.Choice("yes", "Allow", "allow_once")
    private let always = ScriptedACPAgent.Choice("always", "Always", "allow_always")

    private func notices(_ panel: AgentPanelModel) -> [AgentNotice] {
        panel.entries.compactMap { if case .notice(let notice) = $0.kind { notice } else { nil } }
    }

    private func cards(_ panel: AgentPanelModel) -> [AgentPermissionCard] {
        panel.entries.compactMap { if case .permission(let card) = $0.kind { card } else { nil } }
    }

    private func changes(_ panel: AgentPanelModel) -> [AgentFileChange] {
        panel.entries.compactMap { if case .fileChange(let change) = $0.kind { change } else { nil } }
    }

    private func proposals(_ panel: AgentPanelModel) -> [EditProposal] {
        panel.entries.compactMap { if case .proposal(let proposal, _, _) = $0.kind { proposal } else { nil } }
    }

    private func modes(current: String, _ ids: [String]) -> JSONValue {
        [
            "currentModeId": .string(current),
            "availableModes": .array(ids.map { ["id": .string($0), "name": .string($0)] }),
        ]
    }

    // MARK: Permission requests

    @Test func fullAccessAllowsARequestWithoutACardAndPrefersAlways() async throws {
        let setup = try await base.setup(
            [
                [
                    .permission(title: "Edit Garden.md", options: [reject, allow, always], kind: "edit"),
                    .permission(
                        title: "rm -rf Old", options: [allow, reject], kind: "execute",
                        rawInput: ["command": "rm -rf Old"]),
                ]
            ], permission: .full)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Do it"))
        #expect(setup.agent.outcomes == ["permission:always", "permission:yes"])
        #expect(cards(setup.panel).isEmpty)
        #expect(notices(setup.panel).isEmpty)
    }

    @Test func fullAccessNeverAnswersAgainstWhatTheAgentOffered() async throws {
        let setup = try await base.setup(
            [[.permission(title: "Edit Garden.md", options: [reject], kind: "edit")]], permission: .full)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Edit it", wait: false))
        // No option allows the call, so it is the person's to answer.
        #expect(await eventually { !cards(setup.panel).isEmpty })
        setup.panel.answerPermission(try #require(cards(setup.panel).first).id, option: "no")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.agent.outcomes == ["permission:no"])
    }

    @Test func askShowsACardWithEveryChoiceOfTheAgentWhateverTheRequestIs() async throws {
        let setup = try await base.setup(
            [
                [
                    .permission(
                        title: "echo x > Garden.md", options: [allow, always, reject], kind: "execute",
                        rawInput: ["command": "echo x > Garden.md"])
                ]
            ], permission: .ask)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Do it", wait: false))
        #expect(await eventually { !cards(setup.panel).isEmpty })
        let card = try #require(cards(setup.panel).first)
        #expect(card.options.map(\.id) == ["yes", "always", "no"])
        setup.panel.answerPermission(card.id, option: "always")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.agent.outcomes == ["permission:always"])
        #expect(notices(setup.panel).isEmpty)
    }

    @Test func theAutomaticAnswerIsTheAllowOptionOfTheRequest() {
        func request(_ kinds: [ACPPermissionOptionKind]) -> ACPPermissionRequest {
            ACPPermissionRequest(
                sessionID: "s", toolCall: ACPToolCall(json: ["toolCallId": "c", "title": "t"])!,
                options: kinds.enumerated().map {
                    ACPPermissionOption(id: "o\($0.offset)", name: "n", kind: $0.element)
                })
        }
        #expect(ACPAutoAllowHandler.allowOption(in: request([.rejectOnce, .allowOnce, .allowAlways]))?.id == "o2")
        #expect(ACPAutoAllowHandler.allowOption(in: request([.rejectAlways, .allowOnce]))?.id == "o1")
        #expect(ACPAutoAllowHandler.allowOption(in: request([.rejectOnce, .rejectAlways])) == nil)
    }

    // MARK: The mode, the files

    @Test func theModeOfTheAgentIsLeftAlone() async throws {
        let available = modes(current: "acceptEdits", ["default", "acceptEdits", "plan"])
        for access in AgentAccess.allCases {
            let setup = try await base.setup([[.text("ok")]], permission: access, modes: available)
            defer { base.finish(setup) }
            #expect(await base.ask(setup, "Hello"))
            #expect(!setup.agent.outcomes.contains { $0.hasPrefix("mode:") }, "\(access)")
            #expect(notices(setup.panel).isEmpty)
        }
    }

    @Test func fullAccessWritesAndReadsFilesOutsideTheVaultAtOnce() async throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("note62-full-access-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outside) }
        let target = outside.appendingPathComponent("copy/Note.md").path
        let setup = try await base.setup(
            [[.write(path: target, content: "copied\n"), .read(path: target)]], permission: .full)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Copy"))
        #expect(setup.agent.outcomes == ["write:ok", "read:ok"])
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "copied\n")
        #expect(proposals(setup.panel).isEmpty)
    }

    @Test func fullAccessWritesANoteOfTheVaultWithoutAProposalAndShowsTheDiffWithAWayBack() async throws {
        let setup = try await base.setup(
            [[.write(path: "Garden.md", content: "# Garden\n\nreplaced\n")]], permission: .full)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Rewrite"))
        #expect(setup.agent.outcomes == ["write:ok"])
        #expect(proposals(setup.panel).isEmpty)
        let path = setup.folder.url.appendingPathComponent("Garden.md")
        #expect(try String(contentsOf: path, encoding: .utf8) == "# Garden\n\nreplaced\n")
        #expect(await eventually { !changes(setup.panel).isEmpty })
        await setup.panel.undoChange(path: "Garden.md")
        #expect(changes(setup.panel).first?.state == .undone)
        #expect(
            try String(contentsOf: path, encoding: .utf8) == "# Garden\n\n- [ ] Water the plants\n- [ ] Buy seeds\n")
    }

    @Test func askKeepsTheVaultRulesOfTheFiles() async throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("note62-ask-\(UUID().uuidString)").path
        let setup = try await base.setup(
            [
                [
                    .write(path: outside + "/Note.md", content: "x\n"),
                    .write(path: "Garden.md", content: "# Garden\n\nnew\n"),
                ]
            ],
            permission: .ask)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Rewrite", wait: false))
        #expect(await eventually { !proposals(setup.panel).isEmpty })
        // The write inside the vault is a proposal the person approves; the one outside is refused.
        let text = try String(contentsOf: setup.folder.url.appendingPathComponent("Garden.md"), encoding: .utf8)
        #expect(text == "# Garden\n\n- [ ] Water the plants\n- [ ] Buy seeds\n")
        #expect(!FileManager.default.fileExists(atPath: outside))
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
    }

    @Test func changingTheAccessStartsANewConversation() async throws {
        let setup = try await base.setup([[.text("one")], [.text("two")]], permission: .full)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Hello"))
        setup.settings.setAccess(.ask)
        #expect(await eventually { notices(setup.panel).contains(.permissionChanged) })
    }

    // MARK: The notice about full access

    @Test func fullAccessWaitsForTheNoticeOncePerDevice() async throws {
        let store = MemoryAgentSettingsStore(accessNoticeAcknowledged: false)
        let setup = try await base.setup([[.text("ok")]], permission: .full, store: store)
        defer { base.finish(setup) }
        #expect(setup.panel.availability == .needsAccessNotice)
        setup.panel.draft = "Hello"
        #expect(!setup.panel.canSend)
        setup.panel.send()
        #expect(setup.panel.entries.isEmpty)

        setup.panel.acknowledgeAccessNotice()
        #expect(setup.panel.availability == .ready)
        #expect(store.accessNoticeAcknowledged())
        #expect(await base.ask(setup, "Hello"))
        #expect(setup.agent.outcomes.isEmpty)
        // A new model on the same device does not ask again.
        let again = AgentSettingsModel(store: store, secrets: InMemorySecretStore())
        #expect(again.accessNoticeAcknowledged)
    }

    @Test func askNeedsNoNoticeAndTheDirectApiNeitherDoes() async throws {
        let store = MemoryAgentSettingsStore(accessNoticeAcknowledged: false)
        let setup = try await base.setup([[.text("ok")]], permission: .ask, store: store)
        defer { base.finish(setup) }
        #expect(setup.panel.availability == .ready)
        setup.settings.setAccess(.full)
        #expect(setup.panel.availability == .needsAccessNotice)
        setup.panel.selectBackend(.api)
        #expect(setup.panel.availability != .needsAccessNotice)
    }

    @Test func theNoticeIsRememberedOnTheDevice() throws {
        let suite = "note62.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UserDefaultsAgentSettingsStore(defaults: defaults)
        #expect(!first.accessNoticeAcknowledged())
        first.acknowledgeAccessNotice()
        #expect(UserDefaultsAgentSettingsStore(defaults: defaults).accessNoticeAcknowledged())
    }

    // MARK: What the agent changed on its own

    @Test func aNoteChangedWithTheOwnToolsComesWithTheDiffAndCanBeUndone() async throws {
        let setup = try await base.setup(
            [[.ownWrite(path: "Garden.md", content: "# Garden\n\nreplaced\n")]], permission: .full)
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
            [[.ownWrite(path: "Garden.md", content: "# Garden\n\nreplaced\n")]], permission: .full)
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
        let setup = try await base.setup([[.text("Hi")]], permission: .full)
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
            [[.ownWrite(path: "Garden.md", content: "# Garden\n\nreplaced\n")]], permission: .full)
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
            [[.ownWrite(path: "Garden.md", content: "agent\n")]], permission: .full)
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
        let setup = try await base.setup([[.ownWrite(path: "Made.md", content: "new\n")]], permission: .full)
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
        let setup = try await base.setup([[]], permission: .full)
        defer { base.finish(setup) }
        setup.panel.append(.fileChange(AgentFileChange(path: "A.md", kind: .modified, diff: [])))
        setup.panel.append(.fileChange(AgentFileChange(path: "B.md", kind: .created, diff: [], state: .undone)))
        setup.panel.expireChangeCards()
        let states = setup.panel.entries.compactMap { entry -> AgentFileChange.State? in
            if case .fileChange(let change) = entry.kind { change.state } else { nil }
        }
        #expect(states == [.expired, .undone])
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

    @Test func aConversationThatEndsDropsWhatWasKeptForTheUndo() async throws {
        let setup = try await base.setup([[]], permission: .full)
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Hello"))
        #expect(setup.panel.acp.changeClient != nil)
        setup.panel.endACPConversation()
        #expect(setup.panel.acp.changeClient == nil)
    }
}
