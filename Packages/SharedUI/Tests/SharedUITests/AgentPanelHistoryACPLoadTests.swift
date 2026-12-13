import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
extension AgentPanelHistoryACPTests {
    /// Another window encrypts the conversation while the agent is loading the session: the loaded session (it holds the
    /// text of the note) is not used, a new one starts and gets nothing of the earlier conversation.
    @Test func aNoteProtectedWhileTheSessionIsLoadingIsNotSentToTheAgent() async throws {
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

        let agent = ScriptedACPAgent(
            [[.text("Fresh.")]], loadableSessions: ["scripted-1"], loadDelay: .milliseconds(600))
        let second = make(agent)
        defer {
            second.shutdown()
            session.stop()
            try? FileManager.default.removeItem(at: history)
        }
        await second.refreshHistory()
        #expect(second.openConversation(try #require(second.historyItems.first?.id)) == .opened)
        // This window does not see the protection itself, only what another window told the folder.
        second.draft = "Next question"
        second.send()
        #expect(await eventually { agent.outcomes.contains("load:scripted-1") })
        AgentHistoryStore.noteProtected(["Secret.md" + Vault.lockedSuffix], for: history)
        #expect(await eventually { !second.isRunning })
        let sent = promptText(agent)
        #expect(sent.contains("Next question"))
        #expect(!sent.contains("Read Secret"))
        #expect(!sent.contains(secret))
        #expect(second.conversation?.isSealed == true)
        // The loaded session is dropped for a new one.
        #expect(agent.messages.contains { $0["method"]?.stringValue == "session/new" })
    }

    /// An agent that cannot load the session starts a new one: its tools are new cards, whatever IDs they have, and do not
    /// overwrite the restored ones.
    @Test func aNewSessionDoesNotOverwriteTheCardsRestoredFromTheHistory() async throws {
        let setup = try await setup()
        let steps: [ScriptedACPAgent.Step] = [
            .toolCall(id: "t1", title: "Fetch A", kind: "fetch", status: "completed"), .text("Done A."),
        ]
        #expect(await firstConversation(setup, steps))
        let agent = ScriptedACPAgent([
            [.toolCall(id: "t1", title: "Fetch B", kind: "fetch", status: "completed"), .text("Done B.")]
        ])
        let second = panel(setup, agent)
        defer { finish(setup, second) }
        await second.refreshHistory()
        #expect(second.openConversation(try #require(second.historyItems.first?.id)) == .opened)
        #expect(await ask(second, "Again"))
        let titles = second.entries.compactMap { entry -> String? in
            if case .toolCall(let card) = entry.kind { card.title } else { nil }
        }
        // The title of a restored card is not kept (the step describes it), the new one is a card of its own.
        #expect(titles.count == 2)
        #expect(titles.last == "Fetch B")
    }
}
