import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Which agent a new window starts with (#1038): there is no default agent. The panel opens with the agent used last;
/// without one, with the only enabled agent; with several and none used yet it offers the "Start an Agent…" menu.
@MainActor
@Suite struct AgentPanelStartAgentTests {
    private let base = AgentPanelHistoryTests()
    private static let fake = ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp")
    private static let other = ACPAgentCommand(id: "other", name: "Other Agent", executable: "other-acp")

    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    /// A first run that used the agent `fake` and was closed, and a second window of the same vault.
    private func reopen(
        usedLast: ACPAgentCommand = fake, others: [ACPAgentCommand] = [fake, other],
        prepare: (AgentSettingsModel) async -> Void = { _ in }
    ) async throws -> (first: AgentPanelHistoryTests.Setup, second: AgentPanelHistoryTests.Setup) {
        let first = try await base.setup([[.text("x")]])
        first.settings.addACPAgent(preset: usedLast)
        await settle()
        first.panel.selectBackend(.acp(usedLast.id))
        first.panel.shutdown()

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        for agent in others { second.settings.addACPAgent(preset: agent) }
        await prepare(second.settings)
        await settle()
        return (first, second)
    }

    private func close(_ runs: (first: AgentPanelHistoryTests.Setup, second: AgentPanelHistoryTests.Setup)) {
        base.finish(runs.first)
        runs.second.panel.shutdown()
        runs.second.session.stop()
    }

    // MARK: The agent used last

    @Test func theAgentUsedLastIsStartedAmongSeveralEnabledOnes() async throws {
        let runs = try await reopen()
        defer { close(runs) }
        #expect(await runs.second.panel.restoreLastUsed())
        #expect(runs.second.panel.backend == .acp("fake"))
        #expect(runs.second.panel.startOffer(isFound: { _ in true }) == .start(.acp("fake")))
        #expect(runs.second.panel.emptyPanel == .notStarted)
        runs.second.panel.draft = "Hello"
        #expect(runs.second.panel.canSend)
    }

    @Test func aDisabledAgentUsedLastFallsBackToTheMenuAmongSeveral() async throws {
        let runs = try await reopen { settings in settings.setAgent(AgentChoiceKey.acp("fake"), enabled: false) }
        defer { close(runs) }
        _ = await runs.second.panel.restoreLastUsed()
        // The direct API (it has a key here) and "other" are enabled: the person chooses.
        #expect(
            runs.second.panel.startOffer(isFound: { _ in true }) == .choose([.provider(.anthropic), .acp("other")]))
        runs.second.panel.draft = "Hello"
        #expect(!runs.second.panel.canSend)
    }

    @Test func aRemovedAgentUsedLastFallsBackToTheOnlyEnabledOne() async throws {
        let runs = try await reopen(others: [Self.other]) { settings in await settings.removeKey() }
        defer { close(runs) }
        _ = await runs.second.panel.restoreLastUsed()
        #expect(runs.second.panel.backend == .acp("other"))
        #expect(runs.second.panel.startOffer(isFound: { _ in true }) == .start(.acp("other")))
        runs.second.panel.draft = "Hello"
        #expect(runs.second.panel.canSend)
    }

    @Test func aRemovedCopyUsedLastStartsTheCopyThatStayed() async throws {
        // `codex-2` was an extra copy of ChatGPT; the settings removed it when they were read (#1039).
        let copy = ACPAgentCommand(id: "codex-2", name: "ChatGPT", executable: "codex-acp")
        let codex = try #require(ACPAgentCommand.presets.first { $0.id == "codex" })
        let runs = try await reopen(usedLast: copy, others: [codex, Self.other])
        defer { close(runs) }
        #expect(await runs.second.panel.restoreLastUsed())
        #expect(runs.second.panel.backend == .acp("codex"))
    }

    // MARK: Nothing used yet

    @Test func withoutAnAgentUsedTheOnlyEnabledOneIsStarted() async throws {
        let setup = try await base.setup([[.text("x")]])
        defer { base.finish(setup) }
        await setup.settings.removeKey()
        setup.settings.addACPAgent(preset: Self.fake)
        await settle()
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .start(.acp("fake")))
        setup.panel.draft = "Hello"
        #expect(setup.panel.canSend)
    }

    @Test func withoutAnAgentUsedSeveralEnabledOnesGiveTheMenu() async throws {
        let setup = try await base.setup([[.text("x")]])
        defer { base.finish(setup) }
        setup.settings.addACPAgent(preset: Self.fake)
        await settle()
        // The settings no longer prefer a provider: the key of the API and an agent are two agents to choose from.
        setup.panel.draft = "Hello"
        _ = await setup.panel.restoreLastUsed()
        #expect(!setup.panel.canSend)
        #expect(setup.panel.startOffer(isFound: { _ in true }) == .choose([.provider(.anthropic), .acp("fake")]))
    }

    // MARK: Settings with a default agent

    private func settings(defaultAgent: String) throws -> AgentSettings {
        let json = """
            {"acpAgents":[{"id":"fake","name":"Fake Agent","executable":"fake-acp"},\
            {"id":"other","name":"Other Agent","executable":"other-acp"}],"defaultAgentID":"\(defaultAgent)"}
            """
        return try JSONDecoder().decode(AgentSettings.self, from: Data(json.utf8))
    }

    @Test func theOldDefaultAgentIsUsedOnceAsTheAgentUsedLast() async throws {
        let decoded = try settings(defaultAgent: "other")
        let first = try await base.setup([[.text("x")]])
        defer { base.finish(first) }
        first.settings.update { $0 = decoded }
        await settle()
        #expect(first.settings.settings.legacyDefaultAgentID == "other")
        #expect(await first.panel.restoreLastUsed())
        #expect(first.panel.backend == .acp("other"))
        #expect(first.panel.startOffer(isFound: { _ in true }) == .start(.acp("other")))
        // It was used: it is the agent used last now and the old value is gone.
        #expect(first.settings.settings(for: first.session.vault.id).legacyDefaultAgentID == nil)
        first.panel.shutdown()
        let data = try Data(contentsOf: first.history.appendingPathComponent(LastUsedState.fileName))
        #expect(try JSONDecoder().decode(LastUsedState.self, from: data).agent.acpID == "other")
    }

    @Test func theOldDefaultAgentDoesNotOverrideTheAgentUsedLast() async throws {
        let decoded = try settings(defaultAgent: "other")
        let runs = try await reopen { settings in settings.update { $0 = decoded } }
        defer { close(runs) }
        #expect(await runs.second.panel.restoreLastUsed())
        #expect(runs.second.panel.backend == .acp("fake"))
        #expect(runs.second.settings.settings(for: runs.second.session.vault.id).legacyDefaultAgentID == nil)
    }

    @Test func anOldDefaultAgentThatIsGoneIsIgnored() async throws {
        let decoded = try settings(defaultAgent: "removed")
        let first = try await base.setup([[.text("x")]])
        defer { base.finish(first) }
        first.settings.update { $0 = decoded }
        await settle()
        _ = await first.panel.restoreLastUsed()
        #expect(
            first.panel.startOffer(isFound: { _ in true })
                == .choose([.provider(.anthropic), .acp("fake"), .acp("other")]))
    }

    @Test func aDisabledOldDefaultAgentIsNotTakenAndNothingIsWritten() async throws {
        let decoded = try settings(defaultAgent: "other")
        let first = try await base.setup([[.text("x")]])
        defer { base.finish(first) }
        first.settings.update { $0 = decoded }
        first.settings.setAgent(AgentChoiceKey.acp("other"), enabled: false)
        await settle()
        _ = await first.panel.restoreLastUsed()
        // The API (it has a key here) is not taken for the agent the person never chose: the menu stays.
        #expect(first.panel.startOffer(isFound: { _ in true }) == .choose([.provider(.anthropic), .acp("fake")]))
        #expect(first.panel.awaitsChoiceOfAgent)
        first.panel.shutdown()
        #expect(
            !FileManager.default.fileExists(atPath: first.history.appendingPathComponent(LastUsedState.fileName).path))
        #expect(first.settings.settings(for: first.session.vault.id).legacyDefaultAgentID == "other")
    }

    // MARK: iOS

    @Test func theiOSSheetNeedsNoChoiceAmongSeveralAgentsSetUp() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        #expect(await setup.settings.saveKey("test-key", for: .anthropic))
        await setup.settings.refreshAllKeys()
        // The sheet has no menu to start an agent from, so the provider it shows is the choice.
        #expect(setup.panel.awaitsChoiceOfAgent)
        setup.panel.conform(to: .iOS)
        #expect(!setup.panel.awaitsChoiceOfAgent)
        #expect(setup.panel.availability == .ready)
    }

    @Test func theOldDefaultAgentIsNotWrittenAnyMore() throws {
        // `defaultAgentID` is read from old settings; nothing sets it, and a new vault starts without one.
        #expect(AgentSettings.forNewVault.legacyDefaultAgentID == nil)
    }
}
