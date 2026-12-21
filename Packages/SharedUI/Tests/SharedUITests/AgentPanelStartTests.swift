import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The panel before its agent runs (#902): it never switches by itself to a provider nobody chose, says that the agent
/// is not running and starts the default agent of the settings with one button.
@MainActor
@Suite struct AgentPanelStartTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    func setup(keys: [String: String] = [:]) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore(keys))
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: { _, _ in throw ACPError.launchFailed("not used") },
            isSandboxed: false, mcpServers: { _ in [] })
        await settings.refreshAllKeys()
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    /// Lets the panel see the change of the settings (it applies it on the main actor right after the change).
    func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    static let codex = ACPAgentCommand(id: "codex", name: "Codex", executable: "codex-acp")

    // MARK: The reproduction

    @Test func addingAnACPAgentDoesNotSwitchToAProviderWithoutAKey() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        #expect(setup.panel.availability == .noAgent)
        let id = setup.settings.addACPAgent(preset: Self.codex)
        await settle()

        #expect(setup.panel.backend == .acp(id))
        #expect(!setup.panel.isSelected(.anthropic))
        #expect(setup.panel.availability != .notStarted)
        #expect(setup.panel.emptyPanel == .notStarted)
        #expect(!setup.panel.showsAgentIdentity)
        #expect(setup.panel.currentAgentName != AgentSettingsModel.displayName(ofModel: setup.panel.effective.model))
        #expect(!setup.panel.offersModelChoice)
    }

    // MARK: The empty panel and its title

    @Test func withoutAnAgentThePanelPointsToTheSettings() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        #expect(setup.panel.emptyPanel == .noAgent)
        #expect(!setup.panel.showsAgentIdentity)
        #expect(!setup.panel.isAgentRunning)
    }

    @Test func anAgentThatIsSetUpButNotRunningOffersToStartIt() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let id = setup.settings.addACPAgent(preset: Self.codex)
        await settle()
        #expect(setup.panel.emptyPanel == .notStarted)
        #expect(!setup.panel.isAgentRunning)
        #expect(!setup.panel.showsAgentIdentity)
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .start(.acp(id)))
    }

    @Test func aRunningAgentIsNamedWithItsDot() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let id = setup.settings.addACPAgent(preset: Self.codex)
        await settle()
        setup.panel.startConversation(with: .acp(id))
        #expect(setup.panel.isAgentRunning)
        #expect(setup.panel.emptyPanel == .ready)
        #expect(setup.panel.showsAgentIdentity)
        #expect(setup.panel.currentAgentName == "Codex")
    }

    @Test func aProviderWithAKeyShowsItsModelChoiceOnlyOnceItRuns() async throws {
        let setup = try await setup(keys: [ClaudeConfiguration().apiKeyAccount: "test-key"])
        defer { finish(setup) }
        #expect(setup.panel.emptyPanel == .notStarted)
        #expect(!setup.panel.offersModelChoice)
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .start(.provider(.anthropic)))
        setup.panel.startConversation(with: .provider(.anthropic))
        #expect(setup.panel.offersModelChoice)
        #expect(setup.panel.showsAgentIdentity)
    }

    // MARK: Several agents

    @Test func aProviderWithAKeyAndAnAgentAreOfferedToChooseFrom() async throws {
        let setup = try await setup(keys: [ClaudeConfiguration().apiKeyAccount: "test-key"])
        defer { finish(setup) }
        let id = setup.settings.addACPAgent(preset: Self.codex)
        await settle()
        // There is no default agent: nothing is started for the person.
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .choose([.provider(.anthropic), .acp(id)]))
        #expect(!setup.panel.canSend)
    }

    @Test func severalAgentsNoneUsedAreOfferedToChooseFrom() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let first = setup.settings.addACPAgent(preset: Self.codex)
        let second = setup.settings.addACPAgent(
            preset: ACPAgentCommand(id: "other", name: "Other", executable: "other-acp"))
        await settle()
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .choose([.acp(first), .acp(second)]))
        #expect(setup.panel.emptyPanel == .notStarted)
        #expect(!setup.panel.canSend)
        setup.panel.startConversation(with: .acp(second))
        #expect(setup.panel.backend == .acp(second))
        #expect(setup.panel.isAgentRunning)
    }

    @Test func aSecondAgentWithoutADefaultStopsTheFirstFromReceivingMessages() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let first = setup.settings.addACPAgent(preset: Self.codex)
        await settle()
        #expect(setup.panel.backend == .acp(first))
        let second = setup.settings.addACPAgent(
            preset: ACPAgentCommand(id: "other", name: "Other", executable: "other-acp"))
        await settle()
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .choose([.acp(first), .acp(second)]))
        #expect(setup.panel.availability == .notStarted)
        setup.panel.draft = "Hello"
        #expect(!setup.panel.canSend)
        setup.panel.startConversation(with: .acp(first))
        #expect(setup.panel.availability == .ready)
        #expect(setup.panel.canSend)
    }

    @Test func theStartOfThePanelDoesNotPickOneOfMoreAgentsWithoutADefault() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let first = setup.settings.addACPAgent(preset: Self.codex)
        let second = setup.settings.addACPAgent(
            preset: ACPAgentCommand(id: "other", name: "Other", executable: "other-acp"))
        await settle()
        // Nothing was used before (no history either): the start of the panel has no agent to go back to.
        #expect(await setup.panel.restoreLastUsed())
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .choose([.acp(first), .acp(second)]))
        #expect(setup.panel.availability == .notStarted)
        setup.panel.draft = "Hello"
        #expect(!setup.panel.canSend)
    }

    @Test func anAgentThatIsNotFoundIsReportedAsNotSetUp() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        _ = setup.settings.addACPAgent(preset: Self.codex)
        await settle()
        #expect(setup.panel.startOffer(isFound: { _ in false }) == .missing)
    }

    @Test func removingTheRunningAgentEndsItsStart() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let id = setup.settings.addACPAgent(preset: Self.codex)
        await settle()
        setup.panel.startConversation(with: .acp(id))
        await setup.settings.removeACPAgent(id)
        await settle()
        #expect(!setup.panel.isAgentRunning)
        #expect(setup.panel.emptyPanel == .noAgent)
        #expect(!setup.panel.showsAgentIdentity)
    }
}
