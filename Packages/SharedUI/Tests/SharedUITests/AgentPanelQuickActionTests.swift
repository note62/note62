import AgentKit
import Foundation
import IntelligenceKit
import Testing
import VaultKit

@testable import SharedUI

/// A model of the device that answers with a fixed text.
private final class FixedOnDeviceModel: OnDeviceModel, @unchecked Sendable {
    var availability: OnDeviceAvailability
    let answer: String
    private let lock = NSLock()
    private var asked = 0

    init(_ answer: String, availability: OnDeviceAvailability = .available) {
        self.answer = answer
        self.availability = availability
    }

    var calls: Int { lock.withLock { asked } }

    func respond(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        lock.withLock { asked += 1 }
        let answer = answer
        return AsyncThrowingStream { continuation in
            continuation.yield(answer)
            continuation.finish()
        }
    }
}

/// The quick actions of the panel over a fake model of the device: no Apple Intelligence and no key are needed.
@MainActor
@Suite struct AgentPanelQuickActionTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    private func setup(
        onDevice: FixedOnDeviceModel, fallback: ScriptedAgentProvider = ScriptedAgentProvider([]),
        selection: String? = "Buy sedds", note: String = "Garden.md"
    ) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Water\n- [ ] Buy sedds\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        let context = AgentComposerContext(
            note: note, selection: selection.map { AgentContext.Selection(path: note, text: $0) })
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { session.index }, context: { context },
            providerFactory: { _, _ in fallback }, onDevice: onDevice)
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    private func proposal(in panel: AgentPanelModel) -> EditProposal? {
        for entry in panel.entries {
            if case .proposal(let proposal, _, _) = entry.kind { return proposal }
        }
        return nil
    }

    private func notices(in panel: AgentPanelModel) -> [AgentNotice] {
        panel.entries.compactMap { if case .notice(let notice) = $0.kind { notice } else { nil } }
    }

    @Test func fixSpellingOfTheSelectionComesBackAsAProposalAndWritesNothing() async throws {
        let model = FixedOnDeviceModel("Buy seeds")
        let setup = try await setup(onDevice: model)
        defer { finish(setup) }

        setup.panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { !setup.panel.isRunning && proposal(in: setup.panel) != nil })

        let proposal = try #require(proposal(in: setup.panel))
        #expect(proposal.status == .pending)
        #expect(proposal.proposedText == "# Garden\n\n- [ ] Water\n- [ ] Buy seeds\n")
        #expect(proposal.summary == QuickActionText.title(.fixSpelling, .selection))
        #expect(model.calls == 1)
        #expect(notices(in: setup.panel).isEmpty)
        // Never a direct write.
        #expect(try setup.folder.text("Garden.md") == "# Garden\n\n- [ ] Water\n- [ ] Buy sedds\n")

        await setup.panel.approve(proposal.id)
        #expect(try setup.folder.text("Garden.md") == "# Garden\n\n- [ ] Water\n- [ ] Buy seeds\n")
    }

    @Test func excludingAFolderDropsTheQuickActionStoreAndItsPendingProposals() async throws {
        let setup = try await setup(onDevice: FixedOnDeviceModel("Buy seeds"))
        defer { finish(setup) }
        setup.panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { proposal(in: setup.panel) != nil && !setup.panel.isRunning })
        #expect(setup.panel.quickProposals != nil)

        setup.settings.addExcludedFolder("Garden")
        setup.panel.applySettings()

        #expect(setup.panel.quickProposals == nil)
        #expect(proposal(in: setup.panel) == nil)
        #expect(notices(in: setup.panel) == [.foldersChanged])
        // The next action makes a new store with the new exclusions.
        setup.panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(setup.panel.quickExcludedFolders == ["Garden"])
    }

    @Test func rejectingTheProposalLeavesTheNoteAlone() async throws {
        let setup = try await setup(onDevice: FixedOnDeviceModel("Buy seeds"))
        defer { finish(setup) }
        setup.panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { proposal(in: setup.panel) != nil && !setup.panel.isRunning })
        let id = try #require(proposal(in: setup.panel)).id

        await setup.panel.reject(id)

        #expect(proposal(in: setup.panel)?.status == .rejected)
        #expect(try setup.folder.text("Garden.md") == "# Garden\n\n- [ ] Water\n- [ ] Buy sedds\n")
    }

    @Test func wholeNoteSummaryIsAQuotationAboveTheText() async throws {
        let setup = try await setup(onDevice: FixedOnDeviceModel("Two tasks."), selection: nil)
        defer { finish(setup) }

        setup.panel.runQuickAction(.summarize, on: .note)
        #expect(await eventually { proposal(in: setup.panel) != nil && !setup.panel.isRunning })

        let text = try #require(proposal(in: setup.panel)).proposedText
        #expect(text == "> Two tasks.\n\n# Garden\n\n- [ ] Water\n- [ ] Buy sedds\n")
    }

    @Test func unavailableDeviceFallsBackToTheConfiguredProviderAndSaysWhy() async throws {
        let model = FixedOnDeviceModel("never", availability: .unavailable(.appleIntelligenceNotEnabled))
        let fallback = ScriptedAgentProvider([[.text("Buy seeds")]])
        let setup = try await setup(onDevice: model, fallback: fallback)
        defer { finish(setup) }

        setup.panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { proposal(in: setup.panel) != nil && !setup.panel.isRunning })

        #expect(notices(in: setup.panel) == [.onDeviceFallback(.onDeviceUnavailable(.appleIntelligenceNotEnabled))])
        #expect(model.calls == 0)
        #expect(fallback.requests.count == 1)
        #expect(try #require(proposal(in: setup.panel)).proposedText.contains("Buy seeds"))
        #expect(!QuickActionText.fallback(.onDeviceUnavailable(.appleIntelligenceNotEnabled)).isEmpty)
    }

    @Test func aFailureOfTheFallbackIsShownInThePanel() async throws {
        let model = FixedOnDeviceModel("never", availability: .unavailable(.deviceNotEligible))
        let fallback = ScriptedAgentProvider([[.fail(.missingAPIKey)]])
        let setup = try await setup(onDevice: model, fallback: fallback)
        defer { finish(setup) }

        setup.panel.runQuickAction(.explain, on: .note)
        #expect(await eventually { !setup.panel.isRunning })

        #expect(setup.panel.entries.last?.kind == .failure(.missingAPIKey))
        #expect(proposal(in: setup.panel) == nil)
    }

    @Test func nothingRunsWithoutASelectionOrWhileBusy() async throws {
        let model = FixedOnDeviceModel("x")
        let setup = try await setup(onDevice: model, selection: nil)
        defer { finish(setup) }
        setup.panel.refreshContext()

        #expect(!setup.panel.canRunQuickAction(on: .selection))
        #expect(setup.panel.canRunQuickAction(on: .note))
        setup.panel.runQuickAction(.summarize, on: .selection)
        #expect(setup.panel.entries.isEmpty)
        #expect(model.calls == 0)
    }

    @Test func theModelOfTheDeviceIsOneOfTheChoicesAndSaysWhyItCannotBeUsed() async throws {
        let model = FixedOnDeviceModel("x", availability: .unavailable(.modelNotReady))
        let setup = try await setup(onDevice: model)
        defer { finish(setup) }

        #expect(setup.panel.choices.contains(.onDevice))
        setup.panel.selectBackend(.onDevice)
        #expect(setup.panel.backend == .onDevice)
        #expect(setup.panel.availability == .onDeviceUnavailable(.modelNotReady))

        model.availability = .available
        #expect(setup.panel.availability == .ready)
    }

    @Test func everyReasonHasAText() {
        for reason in OnDeviceUnavailableReason.allCases {
            #expect(!QuickActionText.reason(reason).isEmpty)
        }
        for action in QuickAction.allCases {
            #expect(!QuickActionText.name(action).isEmpty)
            for target in QuickActionTarget.allCases { #expect(!QuickActionText.title(action, target).isEmpty) }
        }
    }
}
