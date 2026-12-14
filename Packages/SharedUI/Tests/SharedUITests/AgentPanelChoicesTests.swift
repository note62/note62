import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Which agents the header of the panel offers, by the settings (docs/09, "Nastavení > Agent").
@MainActor
@Suite struct AgentPanelChoicesTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    func setup(sandboxed: Bool = false) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: { _, _ in throw ACPError.launchFailed("not used") },
            isSandboxed: sandboxed, mcpServers: { _ in [] })
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    @Test func theAgentsSwitchedOffInTheSettingsAreNotOffered() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.settings.setAgent(AgentChoiceKey.acp("fake"), enabled: false)
        #expect(setup.panel.acpChoices.isEmpty)
        #expect(!setup.panel.choices.contains(.acp("fake")))
        setup.settings.setAgent(AgentChoiceKey.device, enabled: false)
        #expect(setup.panel.choices == [.api])
    }

    @Test func aSandboxedBuildOffersNoLocalAgent() async throws {
        let setup = try await setup(sandboxed: true)
        defer { finish(setup) }
        #expect(setup.panel.acpChoices.isEmpty)
        #expect(setup.panel.choices == [.api, .onDevice])
    }

    @Test func theSettingsOfTheVaultApplyToItsPanel() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let vault = setup.session.vault.id
        setup.settings.ensureOwnSettings(for: vault)
        setup.settings.setAgent(AgentChoiceKey.acp("fake"), enabled: false, for: vault)
        #expect(setup.panel.acpChoices.isEmpty)
        // Another vault (the global settings) is not touched.
        #expect(setup.settings.settings.isAgentEnabled(AgentChoiceKey.acp("fake")))
    }

    @Test func aNewVaultOffersNoAgentAndPointsToTheSettings() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        // The shared settings were converted before this vault appeared, so it starts empty.
        setup.settings.migrateLegacySettings(vaults: [])
        #expect(setup.panel.choices.isEmpty)
        #expect(setup.panel.providerChoices.isEmpty)
        #expect(setup.panel.availability == .noAgent)
        #expect(!setup.panel.canSend)
        setup.settings.setAgent(AgentChoiceKey.api(.anthropic), enabled: true, for: setup.session.vault.id)
        #expect(setup.panel.choices == [.api])
    }

    @Test func aDisabledProviderIsNotInTheMenuEvenWhenItIsTheConfiguredOne() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        // An ACP agent is the backend, so no provider of the API is selected.
        setup.settings.setAgent(AgentChoiceKey.api(.anthropic), enabled: false)
        #expect(!setup.panel.providerChoices.contains(.anthropic))
    }

    @Test func theModelAndTheAddressOfTheVaultReachTheProviderSelection() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let vault = setup.session.vault.id
        setup.settings.ensureOwnSettings(for: vault)
        setup.settings.updateSettings(for: vault) { $0.providerModels["openai"] = "vault-model" }
        setup.settings.updateSettings(for: nil) { $0.providerModels["openai"] = "global-model" }
        #expect(setup.settings.selection(for: .openAI, vault: vault).model == "vault-model")
        #expect(setup.settings.selection(for: .openAI, vault: nil).model == "global-model")
        setup.settings.updateSettings(for: vault) { $0.ollamaURL = URL(string: "http://localhost:4321") }
        #expect(setup.settings.selection(for: .ollama, vault: vault).baseURL?.absoluteString == "http://localhost:4321")
        #expect(setup.settings.selection(for: .ollama, vault: nil).baseURL == ProviderKind.ollama.defaultBaseURL)
    }

    @Test func aChangeOfThePermissionEndsTheSessionBuiltWithTheOldOne() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        _ = try setup.panel.prepareSession()
        #expect(setup.panel.built?.allowsProposals == true)
        setup.settings.setPermission(.read)
        setup.panel.applySettings()
        #expect(setup.panel.built == nil)
        let session = try setup.panel.prepareSession()
        _ = session
        #expect(setup.panel.built?.allowsProposals == false)
    }

    @Test func theMenuOffersOnlyProvidersThatAreSetUp() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        // Nothing is set up: no key is stored, and Ollama was not set up either.
        #expect(!setup.panel.providerChoices.contains(.anthropic))
        #expect(!setup.panel.providerChoices.contains(.openAI))
        #expect(!setup.panel.providerChoices.contains(.ollama))
        // A stored key offers its provider.
        #expect(await setup.settings.saveKey("sk-test", for: .openAI))
        #expect(setup.panel.providerChoices.contains(.openAI))
        // Ollama: a stored model, or an address, or being the default sets it up.
        setup.settings.setModel("llama3", for: .ollama)
        #expect(setup.panel.providerChoices.contains(.ollama))
        setup.settings.setModel("", for: .ollama)
        #expect(!setup.panel.providerChoices.contains(.ollama))
        #expect(setup.settings.setOllamaURL("http://localhost:11500"))
        #expect(setup.panel.providerChoices.contains(.ollama))
        #expect(setup.settings.setOllamaURL(""))
        setup.settings.setProvider(.ollama)
        #expect(setup.panel.providerChoices.contains(.ollama))
    }

    @Test func theModelOfTheDeviceIsOfferedWhenItIsAvailable() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        #expect(setup.panel.isConfigured(.appleOnDevice) == setup.panel.onDevice.availability.isAvailable)
    }

    @Test func theEmptyPanelPromisesWhatTheBackendCanDo() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        // An ACP agent may write with its own tools: they are refused below the level "Write".
        #expect(setup.panel.emptyNote == .ownToolsRefused)
        setup.settings.setPermission(.write)
        #expect(setup.panel.emptyNote == .ownTools)
        setup.settings.setPermission(.drafts)
        #expect(setup.panel.emptySuggestions.count == 3)
        setup.panel.selectBackend(.api)
        #expect(setup.panel.emptyIntro == .askSearchDraft)
        #expect(setup.panel.emptyNote == .approval)
        setup.settings.setPermission(.read)
        #expect(setup.panel.emptyIntro == .askSearch)
        #expect(setup.panel.emptyNote == .readOnly)
        // The model of the device has no tools: nothing about tasks and no promise to search.
        setup.panel.selectBackend(.onDevice)
        #expect(setup.panel.emptyIntro == .askOpenNote)
        #expect(setup.panel.emptyNote == .answersOnly)
        #expect(setup.panel.emptySuggestions == [.summarizeOpenNote])
    }

    @Test func aPathInTheCardOfAToolIsShownRelativeToTheVault() {
        let root = URL(fileURLWithPath: "/Users/someone/Vault")
        #expect(
            AgentPanelModel.display("Read /Users/someone/Vault/Journal/2026-12-12.md", root: root)
                == "Read Journal/2026-12-12.md")
        let outside = AgentPanelModel.display("Read \(NSHomeDirectory())/Other/a.md", root: root)
        #expect(outside == "Read ~/Other/a.md")
    }
}
