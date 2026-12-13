import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// An ACP agent in the history (docs/08): the session is loaded when the agent can, otherwise the earlier conversation
/// goes as text; a call that may have read any note makes the conversation fail closed. The agents are scripts.
@MainActor
@Suite struct AgentPanelHistoryACPTests {
    struct Setup {
        let folder: TempFolder
        let history: URL
        let session: VaultSession
        let settings: AgentSettingsModel
    }

    func setup() async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Water the plants\n")
        try folder.write("Other.md", "# Other\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let history = folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        return Setup(folder: folder, history: history, session: session, settings: settings)
    }

    func panel(_ setup: Setup, _ agent: ScriptedACPAgent) -> AgentPanelModel {
        AgentPanelModel(
            session: setup.session, settings: setup.settings,
            acpLauncher: { command, directory in
                try await agent.launcher(command, directory)
            }, isSandboxed: false, mcpServers: { _ in [] }, historyDirectory: setup.history)
    }

    func finish(_ setup: Setup, _ panels: AgentPanelModel...) {
        for panel in panels { panel.shutdown() }
        setup.session.stop()
        try? FileManager.default.removeItem(at: setup.history)
        withExtendedLifetime(setup.folder) {}
    }

    func ask(_ panel: AgentPanelModel, _ text: String) async -> Bool {
        panel.draft = text
        panel.send()
        let done = await eventually { !panel.isRunning }
        panel.saveHistoryNow()
        return done
    }

    /// The first conversation, over, with the window closed.
    func firstConversation(_ setup: Setup, _ steps: [ScriptedACPAgent.Step]? = nil) async -> Bool {
        let steps = steps ?? [.text("Earlier answer.")]
        let agent = ScriptedACPAgent([steps])
        let first = panel(setup, agent)
        let done = await ask(first, "Earlier question")
        first.newConversation()
        first.shutdown()
        return done
    }

    func promptText(_ agent: ScriptedACPAgent) -> String {
        agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }.map { "\($0)" }.joined()
    }

    @Test func aSessionThatTheAgentCanLoadIsLoadedAndNoTextIsSent() async throws {
        let setup = try await setup()
        #expect(await firstConversation(setup))
        let agent = ScriptedACPAgent(
            [[.text("Continued.")]], loadableSessions: ["scripted-1"], replay: ["Earlier answer."])
        let second = panel(setup, agent)
        defer { finish(setup, second) }
        await second.refreshHistory()
        let id = try #require(second.historyItems.first?.id)
        #expect(second.openConversation(id) == .opened)
        #expect(await ask(second, "Next question"))
        #expect(agent.outcomes.contains("load:scripted-1"))
        #expect(!promptText(agent).contains("Earlier question"))
        // What the agent replayed while loading is not added to the transcript a second time.
        #expect(second.entries.filter { $0.kind == .assistant(text: "Earlier answer.") }.count == 1)
    }

    @Test func anAgentThatCannotLoadGetsTheEarlierConversationAsText() async throws {
        let setup = try await setup()
        #expect(await firstConversation(setup))
        let agent = ScriptedACPAgent([[.text("Continued.")]])
        let second = panel(setup, agent)
        defer { finish(setup, second) }
        await second.refreshHistory()
        #expect(second.openConversation(try #require(second.historyItems.first?.id)) == .opened)
        #expect(await ask(second, "Next question"))
        #expect(!agent.outcomes.contains { $0.hasPrefix("load:") })
        let sent = promptText(agent)
        #expect(sent.contains("Earlier question"))
        #expect(sent.contains("Earlier answer."))
        #expect(sent.contains("Next question"))
    }

    @Test func aSessionTheAgentDoesNotKnowFallsBackToText() async throws {
        let setup = try await setup()
        #expect(await firstConversation(setup))
        let agent = ScriptedACPAgent([[.text("Continued.")]], loadableSessions: [])
        let second = panel(setup, agent)
        defer { finish(setup, second) }
        await second.refreshHistory()
        #expect(second.openConversation(try #require(second.historyItems.first?.id)) == .opened)
        #expect(await ask(second, "Next question"))
        #expect(agent.outcomes.contains("load:scripted-1"))
        #expect(promptText(agent).contains("Earlier question"))
        #expect(second.entries.last?.kind == .assistant(text: "Continued."))
    }

    @Test func aNoteTheAgentReadIsEvidence() async throws {
        let setup = try await setup()
        let agent = ScriptedACPAgent([[.read(path: "Other.md"), .text("Read it.")]])
        let first = panel(setup, agent)
        defer { finish(setup, first) }
        #expect(await ask(first, "Read Other"))
        let store = AgentHistoryStore(directory: setup.history)
        guard case .plain(let id, _, _)? = store.list().first else {
            Issue.record("expected a conversation")
            return
        }
        let evidence = try #require(store.plainHeader(id)?.evidence)
        #expect(evidence.paths.contains("Other.md"))
        #expect(!evidence.isOpenEnded)
    }

    @Test func aSearchTheAgentRanMakesTheEvidenceOpenEnded() async throws {
        let setup = try await setup()
        let agent = ScriptedACPAgent([
            [.toolCall(id: "t1", title: "grep secret", kind: "search", status: "completed"), .text("Searched.")]
        ])
        let first = panel(setup, agent)
        defer { finish(setup, first) }
        #expect(await ask(first, "Search everything"))
        let store = AgentHistoryStore(directory: setup.history)
        guard case .plain(let id, _, _)? = store.list().first else {
            Issue.record("expected a conversation")
            return
        }
        #expect(try #require(store.plainHeader(id)?.evidence).isOpenEnded)
    }

    /// The text of a protected note never goes to an agent: it cannot be read through the agent, after the note was
    /// encrypted, whether the note or the folder was protected.
    @Test func aProtectedNoteOrFolderCannotBeReadThroughTheAgent() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        _ = try await session.lockFolder("Private")
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let history = folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        let agent = ScriptedACPAgent([[.read(path: "Secret.md"), .read(path: "Private/One.md"), .text("Tried.")]])
        let panel = AgentPanelModel(
            session: session, settings: settings,
            acpLauncher: { command, directory in
                try await agent.launcher(command, directory)
            }, isSandboxed: false, mcpServers: { _ in [] }, historyDirectory: history)
        defer {
            panel.shutdown()
            session.stop()
            try? FileManager.default.removeItem(at: history)
        }
        #expect(await ask(panel, "Read the secrets"))
        #expect(agent.outcomes.filter { $0.hasPrefix("read:error") }.count == 2)
        #expect(!agent.outcomes.contains("read:ok"))
        let store = AgentHistoryStore(directory: history)
        guard case .plain(_, let header?, _)? = store.list().first else {
            Issue.record("expected a conversation")
            return
        }
        #expect(header.evidence?.paths.contains { $0.contains("Secret") || $0.contains("One") } == false)
        #expect(filesContaining(secret, below: history).isEmpty)
    }

    /// An encrypted conversation of an ACP agent is never loaded into the agent (`session/load` would give it everything
    /// that was said, including what it quoted from a note that is protected now), and nothing is sent as text.
    @Test func anEncryptedConversationIsNeverLoadedIntoAnAgent() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let history = folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        func make(_ agent: ScriptedACPAgent) -> AgentPanelModel {
            AgentPanelModel(
                session: session, settings: settings,
                acpLauncher: { command, directory in
                    try await agent.launcher(command, directory)
                }, isSandboxed: false, mcpServers: { _ in [] }, historyDirectory: history)
        }
        let first = make(ScriptedACPAgent([[.read(path: "Secret.md"), .text("It says \(secret).")]]))
        #expect(await ask(first, "Read Secret"))
        first.newConversation()
        first.shutdown()
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")

        let agent = ScriptedACPAgent([[.text("Fresh.")]], loadableSessions: ["scripted-1"])
        let second = make(agent)
        defer {
            second.shutdown()
            session.stop()
            try? FileManager.default.removeItem(at: history)
        }
        await second.refreshHistory()
        let id = try #require(second.historyItems.first?.id)
        #expect(second.historyItems.first?.content == .locked)
        #expect(second.openConversation(id) == .opened)
        #expect(await ask(second, "Next question"))
        #expect(!agent.outcomes.contains { $0.hasPrefix("load:") })
        let sent = promptText(agent)
        #expect(sent.contains("Next question"))
        #expect(!sent.contains("Read Secret"))
        #expect(!sent.contains(secret))
        #expect(filesContaining(secret, below: history).isEmpty)
    }

    /// A conversation that was opened from the history and holds a session of the agent loses it when its note is
    /// protected: the next message neither loads the session nor sends the earlier text.
    @Test func aNoteProtectedWhileAnOpenedConversationIsOpenDropsTheSessionOfTheAgent() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let history = folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        func make(_ agent: ScriptedACPAgent) -> AgentPanelModel {
            AgentPanelModel(
                session: session, settings: settings,
                acpLauncher: { command, directory in
                    try await agent.launcher(command, directory)
                }, isSandboxed: false, mcpServers: { _ in [] }, historyDirectory: history)
        }
        let first = make(ScriptedACPAgent([[.read(path: "Secret.md"), .text("It says \(secret).")]]))
        #expect(await ask(first, "Read Secret"))
        first.newConversation()
        first.shutdown()

        let agent = ScriptedACPAgent([[.text("Fresh.")]], loadableSessions: ["scripted-1"])
        let second = make(agent)
        defer {
            second.shutdown()
            session.stop()
            try? FileManager.default.removeItem(at: history)
        }
        await second.refreshHistory()
        #expect(second.openConversation(try #require(second.historyItems.first?.id)) == .opened)
        try await session.lockNote("Secret.md")
        #expect(second.conversation?.acpResume == nil)
        #expect(second.conversation?.acpSessionID == nil)
        #expect(await ask(second, "Next question"))
        #expect(!agent.outcomes.contains { $0.hasPrefix("load:") })
        let sent = promptText(agent)
        #expect(sent.contains("Next question"))
        #expect(!sent.contains("Read Secret"))
        #expect(!sent.contains(secret))
    }

    /// An agent that cannot load sessions starts a new one: a note that another window protected while it was starting
    /// (this window has not heard of it) must not travel on in the text handed over from the opened conversation.
    @Test func aNoteProtectedWhileAnAgentWithoutLoadStartsDoesNotReachItAsHandedOverText() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let history = folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        func make(
            _ agent: ScriptedACPAgent, servers: @escaping @MainActor (ACPAgentCapabilities) -> [ACPMCPServer]
        ) -> AgentPanelModel {
            AgentPanelModel(
                session: session, settings: settings,
                acpLauncher: { command, directory in
                    try await agent.launcher(command, directory)
                }, isSandboxed: false, mcpServers: servers, historyDirectory: history)
        }
        let first = make(ScriptedACPAgent([[.read(path: "Secret.md"), .text("It says \(secret).")]])) { _ in [] }
        #expect(await ask(first, "Read Secret"))
        first.newConversation()
        first.shutdown()

        let agent = ScriptedACPAgent([[.text("Fresh.")]])
        // Another window protects the note while `session/new` is being prepared; only the registry of the folder knows.
        let second = make(agent) { _ in
            AgentHistoryStore.noteProtected(["Secret.md" + Vault.lockedSuffix], for: history)
            return []
        }
        defer {
            second.shutdown()
            session.stop()
            try? FileManager.default.removeItem(at: history)
        }
        await second.refreshHistory()
        #expect(second.openConversation(try #require(second.historyItems.first?.id)) == .opened)
        #expect(await ask(second, "Next question"))
        let sent = promptText(agent)
        #expect(sent.contains("Next question"))
        #expect(!sent.contains("Read Secret"))
        #expect(!sent.contains(secret))
        #expect(filesContaining(secret, below: history).isEmpty)
    }

    private func evidence(
        _ panel: AgentPanelModel, locations: [String], input: JSONValue? = nil, kind: AgentToolCard.Kind = .read
    ) -> (named: [String], unknown: Bool) {
        var card = AgentToolCard(id: "t", title: "Read", kind: kind, status: .completed, detail: nil, paths: [])
        card.locations = locations
        let step = panel.refreshedStep(of: card, known: nil, wasUnsafe: false, visibility: panel.stepVisibility())
        return panel.evidence(of: card, input: input, step: step)
    }

    @Test func aPathThroughASymbolicLinkOrWithOtherCaseIsStillANoteOfTheVault() async throws {
        let setup = try await setup()
        let link = setup.folder.url.deletingLastPathComponent().appendingPathComponent("link-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: setup.folder.url)
        let panel = panel(setup, ScriptedACPAgent([]))
        defer {
            try? FileManager.default.removeItem(at: link)
            finish(setup, panel)
        }
        #expect(evidence(panel, locations: [link.appendingPathComponent("Garden.md").path]).named == ["Garden.md"])
        #expect(evidence(panel, locations: [setup.folder.url.path.uppercased() + "/Garden.md"]).named == ["Garden.md"])
    }

    /// A location relative to the vault (what many agents send) is evidence like an absolute one.
    @Test func aRelativeLocationIsEvidenceAndAnUnplaceableOneMakesItOpenEnded() async throws {
        let setup = try await setup()
        let panel = panel(setup, ScriptedACPAgent([]))
        defer { finish(setup, panel) }
        let relative = evidence(panel, locations: ["Garden.md"])
        #expect(relative.named == ["Garden.md"])
        #expect(!relative.unknown)
        #expect(evidence(panel, locations: ["./Garden.md"]).named == ["Garden.md"])
        // A relative path that leaves the vault, or the vault itself, cannot be placed: any note may have been read.
        #expect(evidence(panel, locations: ["../elsewhere.md"]).unknown)
        #expect(evidence(panel, locations: ["."]).unknown)
        // An absolute path clearly outside the vault holds no note of it.
        let outside = evidence(panel, locations: ["/etc/hosts"])
        #expect(outside.named.isEmpty)
        #expect(!outside.unknown)
    }

    /// A card that finishes is a change of the conversation even when it names no note: it is saved as finished.
    @Test func aToolCardThatFinishesIsSavedEvenWithoutANamedNote() async throws {
        let setup = try await setup()
        let agent = ScriptedACPAgent([
            [
                .toolCall(id: "t1", title: "Fetch page", kind: "fetch", status: "in_progress"),
                .pause(.seconds(1)),
                .toolUpdate(id: "t1", status: "completed", text: nil),
                .pause(.seconds(5)),
            ]
        ])
        let panel = panel(setup, agent)
        defer { finish(setup, panel) }
        panel.draft = "Fetch it"
        panel.send()
        func status() -> AgentToolCard.Status? {
            panel.entries.compactMap { entry -> AgentToolCard.Status? in
                if case .toolCall(let card) = entry.kind { card.status } else { nil }
            }.last
        }
        #expect(await eventually { status() == .running })
        panel.saveHistoryNow()
        #expect(await eventually { status() == .completed })
        panel.saveHistoryNow()
        #expect(!filesContaining("\"completed\"", below: setup.history).isEmpty)
    }

    /// A plan whose items change is saved with the change.
    @Test func aPlanThatChangesIsSaved() async throws {
        let setup = try await setup()
        let agent = ScriptedACPAgent([
            [
                .plan([.init("Water the plants", "pending")]), .pause(.seconds(1)),
                .plan([.init("Water the plants", "completed")]), .pause(.seconds(5)),
            ]
        ])
        let panel = panel(setup, agent)
        defer { finish(setup, panel) }
        panel.draft = "Plan it"
        panel.send()
        func status() -> AgentPlanItem.Status? {
            panel.entries.compactMap { entry -> AgentPlanItem.Status? in
                if case .plan(let items) = entry.kind { items.first?.status } else { nil }
            }.last
        }
        #expect(await eventually { status() == .pending })
        panel.saveHistoryNow()
        #expect(await eventually { status() == .completed })
        panel.saveHistoryNow()
        #expect(!filesContaining("\"completed\"", below: setup.history).isEmpty)
    }

    /// A step that touched something the agent may not see does not lose what else it read: that stays evidence, and the
    /// step is open ended.
    @Test func aStepThatTouchedAnExcludedFolderKeepsItsEvidenceAndIsOpenEnded() async throws {
        let setup = try await setup()
        setup.settings.addExcludedFolder("Excluded")
        let panel = panel(setup, ScriptedACPAgent([]))
        defer { finish(setup, panel) }
        let read = evidence(panel, locations: ["Garden.md", "Excluded/x.md"])
        #expect(read.named == ["Garden.md"])
        #expect(read.unknown)
        // A search over an excluded folder and a visible one: always open ended.
        let search = evidence(panel, locations: ["Excluded"], kind: .execute)
        #expect(search.unknown)
        let plain = evidence(panel, locations: ["Garden.md"])
        #expect(plain.named == ["Garden.md"])
        #expect(!plain.unknown)
    }

    /// An absolute path outside the vault is only "clearly elsewhere" when it exists here and is another file.
    @Test func anAbsolutePathThatCannotBePlacedMakesTheEvidenceOpenEnded() async throws {
        let setup = try await setup()
        let panel = panel(setup, ScriptedACPAgent([]))
        defer { finish(setup, panel) }
        // The vault as an agent in a container sees it: a path that does not exist on this machine.
        #expect(evidence(panel, locations: ["/workspace/Garden.md"]).unknown)
        #expect(evidence(panel, locations: ["~nobody/Garden.md"]).unknown)
        let hosts = evidence(panel, locations: ["/etc/hosts"])
        #expect(hosts.named.isEmpty)
        #expect(!hosts.unknown)
        // The same file under the firmlink of the data volume.
        let real = setup.folder.url.resolvingSymlinksInPath().path
        let firmlinked = "/System/Volumes/Data" + real + "/Garden.md"
        if FileManager.default.fileExists(atPath: firmlinked) {
            #expect(evidence(panel, locations: [firmlinked]).named == ["Garden.md"])
        }
    }

    /// A note read through a symbolic link of the vault is evidence under both names: the one that gets locked is the real.
    @Test func aNoteReadThroughASymbolicLinkIsEvidenceUnderItsRealPathToo() async throws {
        let setup = try await setup()
        try setup.folder.write("Real/Note.md", "# Note\n")
        try FileManager.default.createSymbolicLink(
            at: setup.folder.url.appendingPathComponent("Alias"),
            withDestinationURL: setup.folder.url.appendingPathComponent("Real"))
        let panel = panel(setup, ScriptedACPAgent([]))
        defer { finish(setup, panel) }
        let result = evidence(panel, locations: ["Alias/Note.md"])
        #expect(Set(result.named) == ["Alias/Note.md", "Real/Note.md"])
    }
}
