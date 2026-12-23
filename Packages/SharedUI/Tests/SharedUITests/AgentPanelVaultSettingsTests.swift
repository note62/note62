import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The settings of the agent that the sheet of iPhone and iPad offers per vault: excluded folders (#1178), the choice
/// of a model and the values stored as on the Mac. Synthetic data, a scripted agent and no network.
@MainActor
@Suite struct AgentPanelVaultSettingsTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let store: MemoryAgentSettingsStore
        let provider: ScriptedAgentProvider
        let panel: AgentPanelModel
    }

    private func setup(
        note: String = "Private/Diary.md", answers: [[ScriptedAgentProvider.Step]] = [],
        key: ProviderChoice? = .anthropic
    ) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        try folder.write("Private/Diary.md", "diary of the garden\n")
        try folder.write("Private/table.csv", "a,b\n1,2\n")
        let session = try await makeIndexedSession(folder)
        let store = MemoryAgentSettingsStore()
        let settings = AgentSettingsModel(store: store, secrets: InMemorySecretStore([:]))
        if let key { #expect(await settings.saveKey("sk-test", for: key.kind)) }
        let provider = ScriptedAgentProvider(answers)
        let context = AgentComposerContext(note: note, selection: .init(path: note, text: "diary"))
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { session.index }, context: { context },
            providerFactory: { _, _ in provider })
        panel.conform(to: .iOS)
        panel.refreshContext()
        return Setup(
            folder: folder, session: session, settings: settings, store: store, provider: provider, panel: panel)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    @Test func theExcludedFolderIsStoredForTheVaultAsOnTheMac() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let vault = setup.session.vault.id
        #expect(setup.settings.addExcludedFolder("/Private/", for: vault))
        #expect(!setup.settings.addExcludedFolder("Private", for: vault))
        #expect(!setup.settings.addExcludedFolder("../Outside", for: vault))
        #expect(setup.store.loadOverride(for: vault)?.excludedFolders == ["Private"])
        // The settings of the device stay as they were: the folder belongs to this vault.
        #expect(setup.store.load().excludedFolders.isEmpty)
        setup.settings.removeExcludedFolder("Private", for: vault)
        #expect(setup.store.loadOverride(for: vault)?.excludedFolders == [])
    }

    @Test func aNoteInAnExcludedFolderIsNotInTheContextOrTheActions() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        #expect(setup.panel.attachedContext.currentNote == "Private/Diary.md")
        #expect(!setup.panel.offeredQuickActions(.iOS).isEmpty)

        setup.settings.addExcludedFolder("Private", for: setup.session.vault.id)
        setup.panel.applySettings()

        #expect(setup.panel.attachedContext.currentNote == nil)
        #expect(setup.panel.attachedContext.selection == nil)
        #expect(setup.panel.openNoteIsOffLimits)
        #expect(setup.panel.offeredQuickActions(.iOS).isEmpty)
    }

    @Test func aFileInAnExcludedFolderIsNotAttached() async throws {
        let setup = try await setup(note: "Garden.md")
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Private", for: setup.session.vault.id)
        await setup.panel.attachFiles([try setup.session.vault.url(for: "Private/table.csv")])
        #expect(setup.panel.fileAttachments.isEmpty)
    }

    @Test func theToolsDoNotReadAnExcludedNote() async throws {
        let read = ScriptedAgentProvider.Step.tool(
            name: "read_note", input: .object(["path": .string("Private/Diary.md")]))
        let setup = try await setup(note: "Garden.md", answers: [[read], [.text("Done.")]])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Private", for: setup.session.vault.id)
        setup.panel.draft = "Read the diary"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning && setup.provider.requests.count == 2 })
        let sent = String(describing: setup.provider.requests[1].messages)
        #expect(!sent.contains("diary of the garden"))
    }

    @Test func theModelIsChosenBeforeTheFirstMessageAndKeptForTheVault() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        #expect(setup.panel.offersModelChoice(.iOS))
        setup.panel.selectModel("claude-haiku-5-5")
        #expect(setup.panel.selectedModel == "claude-haiku-5-5")
        #expect(setup.store.loadOverride(for: setup.session.vault.id)?.model == "claude-haiku-5-5")
    }

    @Test func noModelIsOfferedWithoutAKey() async throws {
        let setup = try await setup(key: nil)
        defer { finish(setup) }
        #expect(!setup.panel.offersModelChoice(.iOS))
    }

    /// A model that the built-in list no longer has (chosen with an older version, or typed) stays the chosen one and is
    /// listed, with an effort only where it has levels.
    @Test func aModelThatIsNoLongerOfferedStaysListed() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.settings.setModel("claude-retired-1", for: .anthropic, vault: setup.session.vault.id)
        setup.panel.applySettings()
        #expect(setup.panel.selectedModel == "claude-retired-1")
        #expect(setup.panel.modelOptions.map(\.id).contains("claude-retired-1"))
        #expect(setup.panel.selectedEffort.map { setup.panel.effortLevels.contains($0) } ?? true)
    }

    @Test func theRulesAreWrittenWithoutReplacingTheTextOfTheOwner() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let vault = setup.session.vault
        #expect(!vault.hasAgentInstructionsFile)
        try setup.folder.write("AGENTS.md", "my own rules\n")
        #expect(vault.hasAgentInstructionsFile)
        let answers = AgentWizardAnswers(name: "Pat")
        #expect(try vault.writeAgentInstructions(answers, languageCode: "en", allowAppend: false) == .needsConfirmation)
        #expect(try vault.writeAgentInstructions(answers, languageCode: "en", allowAppend: true) == .updated)
        let text = try vault.readNote(at: "AGENTS.md")
        #expect(text.hasPrefix("my own rules"))
        #expect(text.contains("Pat"))
    }
}
