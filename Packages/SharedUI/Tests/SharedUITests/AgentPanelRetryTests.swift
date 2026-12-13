import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// "Try Again" after a failed turn: the same message goes to the same recipient, once, and only when it is safe.
@MainActor
@Suite struct AgentPanelRetryTests {
    struct APISetup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let provider: ScriptedAgentProvider
        let panel: AgentPanelModel
    }

    private func apiSetup(_ answers: [[ScriptedAgentProvider.Step]]) async throws -> APISetup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Buy seeds\n")
        let session = try await makeIndexedSession(folder)
        let account = ClaudeConfiguration().apiKeyAccount
        let settings = AgentSettingsModel(
            store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([account: "sk-ant-test-key"]))
        await settings.refreshKey()
        let provider = ScriptedAgentProvider(answers)
        let panel = AgentPanelModel(session: session, settings: settings, providerFactory: { _, _ in provider })
        return APISetup(folder: folder, session: session, settings: settings, provider: provider, panel: panel)
    }

    private func finish(_ panel: AgentPanelModel, _ session: VaultSession, _ folder: TempFolder) {
        panel.shutdown()
        session.stop()
        withExtendedLifetime(folder) {}
    }

    private func ask(_ panel: AgentPanelModel, _ text: String) async -> Bool {
        panel.draft = text
        panel.send()
        return await eventually { !panel.isRunning }
    }

    private func retry(_ panel: AgentPanelModel) async -> Bool {
        panel.retryLastMessage()
        return await eventually { !panel.isRunning }
    }

    private func userTexts(_ panel: AgentPanelModel) -> [String] {
        panel.entries.compactMap { if case .user(let text, _, _) = $0.kind { text } else { nil } }
    }

    private func failureID(_ panel: AgentPanelModel) -> Int? {
        panel.entries.last { if case .failure = $0.kind { true } else { false } }?.id
    }

    private var overloaded: ScriptedAgentProvider.Step {
        .fail(.api(status: 529, type: "overloaded_error", message: "Overloaded", retryAfter: nil))
    }

    // MARK: Direct API

    @Test func retrySendsTheSameMessageOnceAndDropsTheFailure() async throws {
        let setup = try await apiSetup([[.text("Half"), overloaded], [.text("Done.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Water the plants"))
        let failed = try #require(failureID(setup.panel))
        #expect(setup.panel.canRetry(failure: failed))

        #expect(await retry(setup.panel))
        #expect(userTexts(setup.panel) == ["Water the plants"])
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "Done.") })
        #expect(!setup.panel.entries.contains { $0.kind == .assistant(text: "Half") })
        #expect(failureID(setup.panel) == nil)
        #expect(setup.provider.requests.count == 2)
        // The failed attempt left no trace in the history of the session: both requests carry one message.
        #expect(setup.provider.requests.map(\.messages.count) == [1, 1])
    }

    @Test func aNewConversationEndsTheOfferToTryAgain() async throws {
        let setup = try await apiSetup([[.text("Half"), overloaded], [.text("Done.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Water the plants"))
        let failed = try #require(failureID(setup.panel))
        #expect(setup.panel.canRetry(failure: failed))
        setup.panel.startConversation(with: .provider(setup.panel.provider))
        #expect(!setup.panel.canRetry(failure: failed))
        #expect(setup.panel.entries.isEmpty)
        setup.panel.retryLastMessage()
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.provider.requests.count == 1)
    }

    @Test func retryIsNotOfferedWhileATurnRunsOrAfterANewMessage() async throws {
        let setup = try await apiSetup([[overloaded], [.text("Second.")], [.text("Third.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "First"))
        let failed = try #require(failureID(setup.panel))
        #expect(setup.panel.canRetry(failure: failed))

        #expect(await ask(setup.panel, "Next"))
        #expect(!setup.panel.canRetry(failure: failed))
        setup.panel.retryLastMessage()
        #expect(!setup.panel.isRunning)
        #expect(userTexts(setup.panel) == ["First", "Next"])
    }

    @Test func retryIsNotOfferedWhenTheProviderIsSwitchedOff() async throws {
        let setup = try await apiSetup([[overloaded], [.text("Never sent.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Hi"))
        let failed = try #require(failureID(setup.panel))
        setup.settings.setAgent(AgentChoiceKey.api(setup.panel.provider), enabled: false)
        #expect(!setup.panel.canRetry(failure: failed))
        setup.panel.retryLastMessage()
        #expect(!setup.panel.isRunning)
        #expect(setup.provider.requests.count == 1)
    }

    @Test func retryIsNotOfferedAfterSwitchingToAnotherAgent() async throws {
        let setup = try await apiSetup([[overloaded], [.text("Never sent.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Hi"))
        let failed = try #require(failureID(setup.panel))
        setup.panel.selectBackend(.onDevice)
        #expect(!setup.panel.canRetry(failure: failed))
        setup.panel.retryLastMessage()
        #expect(!setup.panel.isRunning)
        #expect(setup.provider.requests.count == 1)
    }

    @Test func aFailureThatCannotBeFixedByTryingAgainOffersNothing() async throws {
        let setup = try await apiSetup([[.fail(.contextTooLarge(characters: 10, limit: 5))]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Hi"))
        let failed = try #require(failureID(setup.panel))
        #expect(!setup.panel.canRetry(failure: failed))
    }

    @Test func aFailedRetryCanBeRetriedAgain() async throws {
        let setup = try await apiSetup([[overloaded], [overloaded], [.text("Finally.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Hi"))
        #expect(await retry(setup.panel))
        let second = try #require(failureID(setup.panel))
        #expect(setup.panel.canRetry(failure: second))
        #expect(await retry(setup.panel))
        #expect(userTexts(setup.panel) == ["Hi"])
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "Finally.") })
    }

    // MARK: ACP

    private struct ACPSetup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let agent: ScriptedACPAgent
        let panel: AgentPanelModel
        let launches: LaunchCounter
    }

    private final class LaunchCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    private func acpSetup(_ prompts: [[ScriptedACPAgent.Step]]) async throws -> ACPSetup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Buy seeds\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let agent = ScriptedACPAgent(prompts)
        let launches = LaunchCounter()
        let panel = AgentPanelModel(
            session: session, settings: settings,
            acpLauncher: { command, directory in
                launches.add()
                return try await agent.launcher(command, directory)
            }, isSandboxed: false)
        return ACPSetup(
            folder: folder, session: session, settings: settings, agent: agent, panel: panel, launches: launches)
    }

    @Test func retryGoesToTheSameAgentInTheSameSession() async throws {
        let setup = try await acpSetup([[.text("Half"), .fail(code: -32000, message: "Busy")], [.text("Fine.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Go"))
        let failed = try #require(failureID(setup.panel))
        #expect(setup.panel.canRetry(failure: failed))

        #expect(await retry(setup.panel))
        #expect(userTexts(setup.panel) == ["Go"])
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "Fine.") })
        #expect(!setup.panel.entries.contains { $0.kind == .assistant(text: "Half") })
        #expect(failureID(setup.panel) == nil)
        // The agent that was running got the second prompt: it was not started again.
        #expect(setup.launches.count == 1)
        let prompts = setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }
        #expect(prompts.count == 2)
    }

    @Test func retryIsRefusedWhenTheAgentIsSwitchedOffOrRemoved() async throws {
        let setup = try await acpSetup([[.fail(code: -32000, message: "Busy")], [.text("Never sent.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Go"))
        let failed = try #require(failureID(setup.panel))
        setup.settings.setAgent(AgentChoiceKey.acp("fake"), enabled: false)
        #expect(!setup.panel.canRetry(failure: failed))
        setup.panel.retryLastMessage()
        #expect(!setup.panel.isRunning)
        let prompts = setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }
        #expect(prompts.count == 1)
    }

    @Test func retryAfterACrashStartsTheSameAgentAgain() async throws {
        let setup = try await acpSetup([[.text("Starting"), .crash], [.text("Back.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        #expect(await ask(setup.panel, "Go"))
        let failed = try #require(failureID(setup.panel))
        #expect(setup.panel.canRetry(failure: failed))
        #expect(await retry(setup.panel))
        #expect(userTexts(setup.panel) == ["Go"])
        #expect(setup.launches.count == 2)
    }

    // MARK: Late updates and a note that cannot be saved

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = false
        var open: Bool { lock.withLock { isOpen } }
        func release() { lock.withLock { isOpen = true } }
    }

    @Test func aFailedPromptWaitsForItsLateUpdatesBeforeOfferingRetry() async throws {
        let setup = try await acpSetup([[.text("Half"), .fail(code: -32000, message: "Busy")], [.text("Fine.")]])
        defer { finish(setup.panel, setup.session, setup.folder) }
        let gate = Gate()
        // The text of the failed turn is held back after the prompt has failed.
        setup.panel.acpEventGate = { event in
            guard case .update(_, .agentMessageChunk) = event else { return }
            while !gate.open { await Task.yield() }
        }
        setup.panel.draft = "Go"
        setup.panel.send()
        #expect(
            await eventually { setup.agent.messages.contains { $0["method"]?.stringValue == "session/prompt" } })
        // The failure is not shown (and retry not offered) while updates of the turn are still to come.
        #expect(failureID(setup.panel) == nil)
        #expect(setup.panel.isRunning)
        gate.release()
        #expect(await eventually { !setup.panel.isRunning })
        let kinds = setup.panel.entries.map(\.kind)
        #expect(kinds.count == 3)
        #expect(kinds.dropFirst().first == .assistant(text: "Half"))
        let failed = try #require(failureID(setup.panel))
        #expect(setup.panel.canRetry(failure: failed))

        #expect(await retry(setup.panel))
        #expect(setup.panel.entries.map(\.kind).contains(.assistant(text: "Fine.")))
        #expect(!setup.panel.entries.map(\.kind).contains(.assistant(text: "HalfFine.")))
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = true
        var isOn: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    @Test func aNoteThatCannotBeSavedKeepsTheRetryOffered() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(
            store: MemoryAgentSettingsStore(),
            secrets: InMemorySecretStore([ClaudeConfiguration().apiKeyAccount: "sk-ant-test-key"]))
        await settings.refreshKey()
        let provider = ScriptedAgentProvider([[overloaded], [.text("Done.")]])
        let saves = Flag()
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { session.index },
            willSend: { _ in saves.isOn }, providerFactory: { _, _ in provider })
        defer { finish(panel, session, folder) }
        #expect(await ask(panel, "Hi"))
        let failed = try #require(failureID(panel))

        saves.isOn = false
        panel.retryLastMessage()
        panel.retryLastMessage()
        #expect(!panel.isRunning)
        #expect(panel.entries.filter { $0.kind == .notice(.noteNotSaved) }.count == 1)
        #expect(panel.canRetry(failure: failed))
        #expect(provider.requests.count == 1)

        saves.isOn = true
        #expect(await retry(panel))
        #expect(userTexts(panel) == ["Hi"])
        #expect(panel.entries.contains { $0.kind == .assistant(text: "Done.") })
        #expect(!panel.entries.contains { $0.kind == .notice(.noteNotSaved) })
    }
}
