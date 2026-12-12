import AgentKit
import Foundation
import IntelligenceKit
import Testing
import VaultKit

@testable import SharedUI

/// A model of the device that answers with a fixed text.
private final class FakeDeviceModel: OnDeviceModel, @unchecked Sendable {
    var availability: OnDeviceAvailability
    init(availability: OnDeviceAvailability = .available) { self.availability = availability }

    func respond(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            continuation.yield("Device answer.")
            continuation.finish()
        }
    }
}

/// The choice of the AI provider in the settings and in the panel, over fake providers: nothing here opens a
/// connection or reads a real key.
@MainActor
@Suite struct ProviderChoiceTests {
    // MARK: Settings

    @Test func theDefaultProviderIsClaudeWithItsDefaults() {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        #expect(model.settings.provider == .anthropic)
        for kind in ProviderKind.allCases where kind != .anthropic {
            #expect(model.model(for: kind) == kind.defaultModel)
        }
        #expect(model.model(for: .anthropic) == ClaudeConfiguration.defaultModel)
        #expect(model.ollamaURL == ProviderKind.ollama.defaultBaseURL)
    }

    @Test func choiceAndModelsAreStoredPerProviderAndSurviveReloading() {
        let store = MemoryAgentSettingsStore()
        let model = AgentSettingsModel(store: store, secrets: InMemorySecretStore())
        model.setProvider(.gemini)
        model.setModel("gpt-4o", for: .openAI)
        model.setModel("gemini-2.5-pro", for: .gemini)
        model.setModel("claude-opus-5-5", for: .anthropic)
        let reloaded = AgentSettingsModel(store: store, secrets: InMemorySecretStore())
        #expect(reloaded.settings.provider == .gemini)
        #expect(reloaded.model(for: .openAI) == "gpt-4o")
        #expect(reloaded.model(for: .gemini) == "gemini-2.5-pro")
        #expect(reloaded.model(for: .anthropic) == "claude-opus-5-5")
        #expect(reloaded.model(for: .ollama) == ProviderKind.ollama.defaultModel)

        // An empty ID brings the default back.
        reloaded.setModel("  ", for: .openAI)
        #expect(reloaded.model(for: .openAI) == ProviderKind.openAI.defaultModel)
    }

    @Test func settingsFromAnOlderVersionStillLoad() throws {
        let old = Data(#"{"model":"claude-opus-5-5","excludedFolders":["A"]}"#.utf8)
        let settings = try JSONDecoder().decode(AgentSettings.self, from: old)
        #expect(settings.provider == .anthropic)
        #expect(settings.model == "claude-opus-5-5")
        #expect(settings.providerModels.isEmpty)
        let unknown = Data(#"{"provider":"nope","ollamaURL":"https://example.com"}"#.utf8)
        let decoded = try JSONDecoder().decode(AgentSettings.self, from: unknown)
        #expect(decoded.provider == .anthropic)
        #expect(decoded.ollamaURL == nil)
    }

    @Test func ollamaAcceptsOnlyALoopbackAddress() {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        #expect(model.setOllamaURL("http://localhost:9999"))
        #expect(model.ollamaURL == URL(string: "http://localhost:9999"))
        #expect(!model.setOllamaURL("https://ollama.example.com"))
        #expect(!model.setOllamaURL("http://192.168.0.4:11434"))
        #expect(!model.setOllamaURL("not a url"))
        #expect(model.ollamaURL == URL(string: "http://localhost:9999"))
        #expect(model.setOllamaURL(""))
        #expect(model.ollamaURL == ProviderKind.ollama.defaultBaseURL)
        #expect(model.settings.ollamaURL == nil)
    }

    @Test func eachProviderHasItsOwnKeyInTheSecretStoreOnly() async throws {
        let secrets = InMemorySecretStore()
        let store = MemoryAgentSettingsStore()
        let model = AgentSettingsModel(store: store, secrets: secrets)
        #expect(await model.saveKey(" sk-openai-secret \n", for: .openAI))
        #expect(await model.saveKey("gemini-secret", for: .gemini))
        #expect(model.keyState(for: .openAI) == .stored)
        #expect(model.keyState(for: .gemini) == .stored)
        #expect(model.keyState == .unknown)
        #expect(try await secrets.secret(for: ProviderKind.openAI.apiKeyAccount) == "sk-openai-secret")
        #expect(try await secrets.secret(for: ProviderKind.gemini.apiKeyAccount) == "gemini-secret")
        #expect(try await secrets.secret(for: ProviderKind.anthropic.apiKeyAccount) == nil)

        model.setProvider(.openAI)
        let saved = String(bytes: try JSONEncoder().encode(store.load()), encoding: .utf8) ?? ""
        #expect(!saved.contains("secret"))

        await model.refreshAllKeys()
        #expect(model.keyState(for: .anthropic) == .missing)
        await model.removeKey(for: .openAI)
        #expect(model.keyState(for: .openAI) == .missing)
        #expect(try await secrets.secret(for: ProviderKind.openAI.apiKeyAccount) == nil)
        #expect(model.keyState(for: .gemini) == .stored)
    }

    @Test func aFailingSecretStoreNamesNoKey() async {
        struct Failing: SecretStore {
            func secret(for account: String) async throws -> String? { throw AgentError.secretStore("denied") }
            func setSecret(_ value: String, for account: String) async throws { throw AgentError.secretStore("denied") }
            func removeSecret(for account: String) async throws { throw AgentError.secretStore("denied") }
        }
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: Failing())
        #expect(await !model.saveKey("sk-hidden-value", for: .gemini))
        guard case .unavailable(let message) = model.keyState(for: .gemini) else {
            Issue.record("expected unavailable")
            return
        }
        #expect(!message.contains("sk-hidden-value"))
    }

    @Test func theSelectionCarriesTheModelAndOnlyOllamaGetsAnAddress() {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        model.setModel("qwen3", for: .ollama)
        model.setOllamaURL("http://127.0.0.1:8080")
        let ollama = model.selection(for: .ollama)
        #expect(ollama.model == "qwen3")
        #expect(ollama.baseURL == URL(string: "http://127.0.0.1:8080"))
        #expect(model.selection(for: .openAI).baseURL == nil)
        #expect(model.selection(for: .appleOnDevice).providerSettings == nil)
        #expect(model.makeProvider(for: .appleOnDevice) == nil)
        #expect(model.makeProvider(for: .gemini) != nil)
        model.setProvider(.openAI)
        #expect(model.makeSelectedProvider()?.id == model.makeProvider(for: .openAI)?.id)
    }

    @Test func ollamaIsLocalAndNeedsNoKeyWhileTheOthersDo() {
        #expect(ProviderChoice.ollama.isLocal)
        #expect(ProviderChoice.appleOnDevice.isLocal)
        #expect(!ProviderChoice.openAI.isLocal)
        #expect(!ProviderChoice.ollama.requiresAPIKey)
        #expect(!ProviderChoice.appleOnDevice.requiresAPIKey)
        #expect(ProviderChoice.gemini.requiresAPIKey)
        #expect(ProviderChoice.allCases.count == 5)
    }

    // MARK: Panel

    /// The choices the builder was asked for.
    final class SelectionLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [ProviderSelection] = []
        var selections: [ProviderSelection] { lock.withLock { items } }
        func record(_ selection: ProviderSelection) { lock.withLock { items.append(selection) } }
    }

    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
        let log: SelectionLog
        let providers: [ProviderChoice: ScriptedAgentProvider]
    }

    /// A panel whose builder serves a fake provider per choice (none for the device unless `withDevice`).
    private func setup(
        defaultProvider: ProviderChoice = .anthropic, keys: [ProviderKind] = [.anthropic, .openAI, .gemini],
        device: FakeDeviceModel = FakeDeviceModel()
    ) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Water the plants\n")
        let session = try await makeIndexedSession(folder)
        var secrets: [String: String] = [:]
        for kind in keys { secrets[kind.apiKeyAccount] = "test-key-\(kind.rawValue)" }
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore(secrets))
        settings.setProvider(defaultProvider)
        await settings.refreshAllKeys()
        let providers = Dictionary(
            uniqueKeysWithValues: ProviderChoice.allCases.map {
                ($0, ScriptedAgentProvider([[.text("Answer of \($0.rawValue).")], [.text("Again.")]]))
            })
        let log = SelectionLog()
        let panel = AgentPanelModel(
            session: session, settings: settings,
            providerBuilder: { selection, _ in
                log.record(selection)
                return providers[selection.choice]
            }, onDevice: device)
        return Setup(folder: folder, session: session, settings: settings, panel: panel, log: log, providers: providers)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    private func ask(_ setup: Setup, _ text: String) async -> Bool {
        setup.panel.draft = text
        setup.panel.send()
        return await eventually { !setup.panel.isRunning }
    }

    @Test func thePanelStartsWithTheProviderOfTheSettings() async throws {
        let setup = try await setup(defaultProvider: .gemini)
        defer { finish(setup) }
        #expect(setup.panel.provider == .gemini)
        #expect(setup.panel.backend == .api)
        #expect(await ask(setup, "Hi"))
        #expect(setup.providers[.gemini]?.requests.count == 1)
        #expect(setup.providers[.anthropic]?.requests.isEmpty == true)
        #expect(setup.log.selections.last?.model == ProviderKind.gemini.defaultModel)
    }

    @Test func choosingAnotherProviderKeepsTheConversationAndHandsItOver() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        #expect(await ask(setup, "First"))
        let before = setup.panel.entries.count
        #expect(before > 0)
        setup.panel.selectProvider(.openAI)
        #expect(setup.panel.provider == .openAI)
        // The conversation stays, with a divider; only the + button starts a new one.
        #expect(setup.panel.entries.count == before + 1)
        #expect(setup.panel.entries.last?.kind == .notice(.switchedTo(ProviderChoice.openAI.displayName)))
        #expect(await ask(setup, "Second"))
        #expect(setup.providers[.openAI]?.requests.count == 1)
        let messages = try #require(setup.providers[.openAI]?.requests.first?.messages)
        #expect(messages.map(\.role) == [.user, .assistant, .user])
        #expect(messages.first?.text == "First")
        #expect(messages.last?.text.contains("Second") == true)
        setup.panel.newConversation()
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.providers[.anthropic]?.requests.count == 1)
        #expect(setup.log.selections.last?.choice == .openAI)
    }

    @Test func thePanelChoiceDoesNotChangeTheDefaultInTheSettings() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.panel.selectProvider(.openAI)
        #expect(setup.settings.settings.provider == .anthropic)
    }

    @Test func aChangedDefaultMovesAPanelThatWasNotChosenByHand() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.settings.setProvider(.gemini)
        #expect(await eventually { setup.panel.provider == .gemini })

        setup.panel.selectProvider(.openAI)
        setup.settings.setProvider(.anthropic)
        try await Task.sleep(for: .milliseconds(150))
        #expect(setup.panel.provider == .openAI)
    }

    @Test func aModelChangedInTheSettingsAppliesToTheNextRequest() async throws {
        let setup = try await setup(defaultProvider: .openAI)
        defer { finish(setup) }
        #expect(await ask(setup, "One"))
        setup.settings.setModel("gpt-4o", for: .openAI)
        #expect(await ask(setup, "Two"))
        let models = setup.log.selections.compactMap(\.model)
        #expect(models.first == ProviderKind.openAI.defaultModel)
        #expect(models.last == "gpt-4o")
    }

    @Test func aProviderWithoutAKeyAsksForOne() async throws {
        let setup = try await setup(keys: [.anthropic])
        defer { finish(setup) }
        setup.panel.selectProvider(.gemini)
        await setup.settings.refreshKey(for: .gemini)
        #expect(setup.panel.availability == .needsAPIKey)
        setup.panel.draft = "Hello"
        #expect(!setup.panel.canSend)
        #expect(await setup.settings.saveKey("g-key", for: .gemini))
        #expect(setup.panel.availability == .ready)
    }

    @Test func ollamaNeedsNoKey() async throws {
        let setup = try await setup(keys: [])
        defer { finish(setup) }
        setup.panel.selectProvider(.ollama)
        await setup.settings.refreshAllKeys()
        #expect(setup.panel.availability == .ready)
        #expect(await ask(setup, "Hi"))
        #expect(setup.providers[.ollama]?.requests.count == 1)
        #expect(setup.log.selections.last?.baseURL == ProviderKind.ollama.defaultBaseURL)
    }

    @Test func theDeviceModelIsItsOwnBackendAndSaysWhyItCannotBeUsed() async throws {
        let device = FakeDeviceModel(availability: .unavailable(.modelNotReady))
        let setup = try await setup(keys: [], device: device)
        defer { finish(setup) }
        setup.panel.selectProvider(.appleOnDevice)
        #expect(setup.panel.backend == .onDevice)
        #expect(setup.panel.isSelected(.appleOnDevice))
        #expect(!setup.panel.isSelected(.openAI))
        #expect(setup.panel.availability == .onDeviceUnavailable(.modelNotReady))
        setup.panel.draft = "Hello"
        #expect(!setup.panel.canSend)
        device.availability = .available
        #expect(setup.panel.availability == .ready)
    }

    @Test func aDefaultOfTheDeviceModelStartsThePanelOnTheDevice() async throws {
        let setup = try await setup(defaultProvider: .appleOnDevice, keys: [])
        defer { finish(setup) }
        #expect(setup.panel.backend == .onDevice)
        #expect(setup.panel.provider == .appleOnDevice)
        // Back to the API: the provider is a remote one again.
        setup.panel.selectBackend(.api)
        #expect(setup.panel.provider == .anthropic)
        setup.panel.selectProvider(.gemini)
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.isSelected(.gemini))
    }

    @Test func theQuickActionFallbackIsTheProviderSelectedInTheSettings() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Buy sedds\n")
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let secrets = InMemorySecretStore([ProviderKind.openAI.apiKeyAccount: "k"])
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: secrets)
        settings.setProvider(.openAI)
        settings.setModel("gpt-4o", for: .openAI)
        let fake = ScriptedAgentProvider([[.text("Buy seeds")]])
        let log = SelectionLog()
        let context = AgentComposerContext(
            note: "Garden.md", selection: AgentContext.Selection(path: "Garden.md", text: "Buy sedds"))
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { session.index }, context: { context },
            providerBuilder: { selection, _ in
                log.record(selection)
                return fake
            }, onDevice: FakeDeviceModel(availability: .unavailable(.deviceNotEligible)))
        defer { panel.shutdown() }
        panel.runQuickAction(.fixSpelling, on: .selection)
        #expect(await eventually { fake.requests.count == 1 && !panel.isRunning })
        #expect(log.selections.contains { $0.choice == .openAI && $0.model == "gpt-4o" })
    }

    @Test func goingBackFromAnAcpAgentKeepsTheChosenProvider() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let id = setup.settings.addACPAgent(preset: ACPAgentCommand.presets[0])
        setup.panel.selectProvider(.openAI)
        setup.panel.selectBackend(.acp(id))
        #expect(setup.panel.backend == .acp(id))
        setup.panel.selectProvider(.openAI)
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.provider == .openAI)
    }
}
