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

    private func setup(sandboxed: Bool = false) async throws -> Setup {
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

    private func finish(_ setup: Setup) {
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
        setup.settings.setUsesOwnSettings(true, for: vault)
        setup.settings.setAgent(AgentChoiceKey.acp("fake"), enabled: false, for: vault)
        #expect(setup.panel.acpChoices.isEmpty)
        // Another vault (the global settings) is not touched.
        #expect(setup.settings.settings.isAgentEnabled(AgentChoiceKey.acp("fake")))
    }

}
