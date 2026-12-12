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

    private func setup() async throws -> Setup {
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

    private func panel(_ setup: Setup, _ agent: ScriptedACPAgent) -> AgentPanelModel {
        AgentPanelModel(
            session: setup.session, settings: setup.settings,
            acpLauncher: { command, directory in
                try await agent.launcher(command, directory)
            }, isSandboxed: false, mcpServers: { _ in [] }, historyDirectory: setup.history)
    }

    private func finish(_ setup: Setup, _ panels: AgentPanelModel...) {
        for panel in panels { panel.shutdown() }
        setup.session.stop()
        try? FileManager.default.removeItem(at: setup.history)
        withExtendedLifetime(setup.folder) {}
    }

    private func ask(_ panel: AgentPanelModel, _ text: String) async -> Bool {
        panel.draft = text
        panel.send()
        let done = await eventually { !panel.isRunning }
        panel.saveHistoryNow()
        return done
    }

    /// The first conversation, over, with the window closed.
    private func firstConversation(_ setup: Setup, steps: [ScriptedACPAgent.Step] = [.text("Earlier answer.")]) async
        -> Bool
    {
        let agent = ScriptedACPAgent([steps])
        let first = panel(setup, agent)
        let done = await ask(first, "Earlier question")
        first.newConversation()
        first.shutdown()
        return done
    }

    private func promptText(_ agent: ScriptedACPAgent) -> String {
        agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }.map { "\($0)" }.joined()
    }

    @Test func aSessionThatTheAgentCanLoadIsLoadedAndNoTextIsSent() async throws {
        let setup = try await setup()
        #expect(await firstConversation(setup))
        let agent = ScriptedACPAgent(
            [[.text("Continued.")]], loadableSessions: ["scripted-1"], replay: ["Earlier answer."])
        let second = panel(setup, agent)
        defer { finish(setup, second) }
        second.refreshHistory()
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
        second.refreshHistory()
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
        second.refreshHistory()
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
        let record = try store.readPlain(id)
        #expect(record.evidence.paths.contains("Other.md"))
        #expect(!record.evidence.isOpenEnded)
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
        #expect(try store.readPlain(id).evidence.isOpenEnded)
    }
}
