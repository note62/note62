import AgentKit
import Foundation
import IntelligenceKit
import Testing
import VaultKit

@testable import SharedUI

/// The quick actions of the panel over a scripted provider: no key and no network are needed.
@MainActor
@Suite struct AgentPanelQuickActionTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    private func setup(
        provider: ScriptedAgentProvider = ScriptedAgentProvider([]),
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
            providerFactory: { _, _ in provider })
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

    @Test func quickActionsUseAProviderThatIsSetUpWhenTheOneOfTheSettingsIsNot() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Buy sedds\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        #expect(await settings.saveKey("sk-openai", for: .openAI))
        // Only OpenAI is set up (no radio button chooses a provider any more): Anthropic, the default, has no key.
        let used = ChoiceBox()
        let provider = ScriptedAgentProvider([[.text("Buy seeds")]])
        let context = AgentComposerContext(
            note: "Garden.md", selection: .init(path: "Garden.md", text: "Buy sedds"))
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { session.index }, context: { context },
            providerBuilder: { selection, _ in
                used.choices.append(selection.choice)
                return provider
            })
        defer {
            panel.shutdown()
            session.stop()
            withExtendedLifetime(folder) {}
        }
        panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { !panel.isRunning })
        #expect(used.choices == [.openAI])
    }

    final class ChoiceBox: @unchecked Sendable { var choices: [ProviderChoice] = [] }

    @Test func fixSpellingOfTheSelectionComesBackAsAProposalAndWritesNothing() async throws {
        let provider = ScriptedAgentProvider([[.text("Buy seeds")]])
        let setup = try await setup(provider: provider)
        defer { finish(setup) }

        setup.panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { !setup.panel.isRunning && proposal(in: setup.panel) != nil })

        let found = try #require(proposal(in: setup.panel))
        #expect(found.status == .pending)
        #expect(found.proposedText == "# Garden\n\n- [ ] Water\n- [ ] Buy seeds\n")
        #expect(found.summary == QuickActionText.title(.fixSpelling, .selection))
        #expect(provider.requests.count == 1)
        #expect(notices(in: setup.panel).isEmpty)
        // Never a direct write.
        #expect(try setup.folder.text("Garden.md") == "# Garden\n\n- [ ] Water\n- [ ] Buy sedds\n")

        await setup.panel.approve(found.id)
        #expect(try setup.folder.text("Garden.md") == "# Garden\n\n- [ ] Water\n- [ ] Buy seeds\n")
    }

    @Test func excludingAFolderDropsTheQuickActionStoreAndItsPendingProposals() async throws {
        let setup = try await setup(provider: ScriptedAgentProvider([[.text("Buy seeds")], [.text("Buy seeds")]]))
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
        let setup = try await setup(provider: ScriptedAgentProvider([[.text("Buy seeds")], [.text("Buy seeds")]]))
        defer { finish(setup) }
        setup.panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { proposal(in: setup.panel) != nil && !setup.panel.isRunning })
        let id = try #require(proposal(in: setup.panel)).id

        await setup.panel.reject(id)

        #expect(proposal(in: setup.panel)?.status == .rejected)
        #expect(try setup.folder.text("Garden.md") == "# Garden\n\n- [ ] Water\n- [ ] Buy sedds\n")
    }

    @Test func wholeNoteSummaryIsAQuotationAboveTheText() async throws {
        let setup = try await setup(provider: ScriptedAgentProvider([[.text("Two tasks.")]]), selection: nil)
        defer { finish(setup) }

        setup.panel.runQuickAction(.summarize, on: .note)
        #expect(await eventually { proposal(in: setup.panel) != nil && !setup.panel.isRunning })

        let text = try #require(proposal(in: setup.panel)).proposedText
        #expect(text == "> Two tasks.\n\n# Garden\n\n- [ ] Water\n- [ ] Buy sedds\n")
    }

    @Test func aFailureOfTheProviderIsShownInThePanel() async throws {
        let provider = ScriptedAgentProvider([[.fail(.missingAPIKey)]])
        let setup = try await setup(provider: provider)
        defer { finish(setup) }

        setup.panel.runQuickAction(.explain, on: .note)
        #expect(await eventually { !setup.panel.isRunning })

        #expect(setup.panel.entries.last?.kind == .failure(.missingAPIKey))
        #expect(proposal(in: setup.panel) == nil)
    }

    @Test func nothingRunsWithoutASelectionOrWhileBusy() async throws {
        let provider = ScriptedAgentProvider([])
        let setup = try await setup(provider: provider, selection: nil)
        defer { finish(setup) }
        setup.panel.refreshContext()

        #expect(!setup.panel.canRunQuickAction(on: .selection))
        #expect(setup.panel.canRunQuickAction(on: .note))
        setup.panel.runQuickAction(.summarize, on: .selection)
        #expect(setup.panel.entries.isEmpty)
        #expect(provider.requests.isEmpty)
    }

    @Test func everyActionHasAText() {
        for action in QuickAction.allCases {
            #expect(!QuickActionText.name(action).isEmpty)
            for target in QuickActionTarget.allCases { #expect(!QuickActionText.title(action, target).isEmpty) }
        }
    }
}
