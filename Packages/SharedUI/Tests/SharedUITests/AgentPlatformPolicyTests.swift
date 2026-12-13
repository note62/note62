import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Which agents the iOS sheet offers (docs/09, "iPhone a iPad").
@MainActor
@Suite struct AgentPlatformPolicyTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    func setup(defaultAgent: Bool = false, provider: ProviderChoice = .anthropic) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        if defaultAgent {
            settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
            settings.setDefaultAgent("fake")
        }
        settings.setProvider(provider)
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: { _, _ in throw ACPError.launchFailed("not used") },
            isSandboxed: false, mcpServers: { _ in [] })
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    @Test func iOSOffersTheDirectAPIOnly() {
        let policy = AgentPlatformPolicy.iOS
        #expect(policy.offers(AgentBackend.api))
        #expect(!policy.offers(AgentBackend.onDevice))
        #expect(!policy.offers(AgentBackend.acp("claude-code")))
        #expect(policy.offers(ProviderChoice.anthropic))
        #expect(policy.offers(ProviderChoice.openAI))
        #expect(policy.offers(ProviderChoice.gemini))
        #expect(!policy.offers(ProviderChoice.ollama))
        #expect(!policy.offers(ProviderChoice.appleOnDevice))
    }

    @Test func theMacOffersEverything() {
        let policy = AgentPlatformPolicy.unrestricted
        #expect(policy.offers(AgentBackend.onDevice))
        #expect(policy.offers(AgentBackend.acp("claude-code")))
        #expect(policy.offers(ProviderChoice.appleOnDevice))
        #expect(policy.offers(ProviderChoice.ollama))
    }

    @Test func aLocalAgentOfTheSettingsIsNotOfferedOnIOS() async throws {
        let setup = try await setup(defaultAgent: true)
        defer { finish(setup) }
        #expect(setup.panel.acpChoices == [.acp("fake")])
        #expect(setup.panel.choices.filter { AgentPlatformPolicy.iOS.offers($0) } == [.api])
    }

    @Test func aLocalDefaultAgentMovesThePanelToTheAPI() async throws {
        let setup = try await setup(defaultAgent: true)
        defer { finish(setup) }
        #expect(setup.panel.backend == .acp("fake"))
        setup.panel.conform(to: .iOS)
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.provider == .anthropic)
    }

    @Test func theModelOfTheDeviceMovesThePanelToTheAPI() async throws {
        let setup = try await setup(provider: .appleOnDevice)
        defer { finish(setup) }
        #expect(setup.panel.backend == .onDevice)
        setup.panel.conform(to: .iOS)
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.provider == .anthropic)
    }

    @Test func aPanelThatAlreadyFitsIsLeftAlone() async throws {
        let setup = try await setup(provider: .openAI)
        defer { finish(setup) }
        setup.panel.conform(to: .iOS)
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.provider == .openAI)
    }

    @Test func theMacPolicyChangesNothing() async throws {
        let setup = try await setup(defaultAgent: true)
        defer { finish(setup) }
        setup.panel.conform(to: .unrestricted)
        #expect(setup.panel.backend == .acp("fake"))
    }

    @Test func withoutAKeyNoAgentIsSetUp() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        await setup.settings.refreshAllKeys()
        #expect(!setup.panel.hasConfiguredAgent(.iOS))
        #expect(setup.panel.offeredProviders(.iOS).isEmpty)
    }

    @Test func aStoredKeySetsUpTheProvider() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let stored = await setup.settings.saveKey("test-key", for: .openAI)
        #expect(stored)
        #expect(setup.panel.hasConfiguredAgent(.iOS))
        #expect(setup.panel.offeredProviders(.iOS) == [.openAI])
    }
}
