import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

/// "Agents via API" (#1040): one row per provider, its status, when its toggle works, and how older settings read.
@MainActor
@Suite struct APIAgentRowsTests {
    private func rows(
        _ settings: AgentSettings, keys: [ProviderKind: APIKeyState] = [:], ollama: OllamaReachability = .notRunning
    ) -> [APIAgentRow] {
        APIAgentRows.rows(
            settings: settings, keyState: { keys[$0] ?? .missing }, ollama: ollama,
            model: { "model-\($0.rawValue)" })
    }

    private func row(_ choice: ProviderChoice, in rows: [APIAgentRow]) throws -> APIAgentRow {
        try #require(rows.first { $0.choice == choice })
    }

    private func decode(_ json: String) throws -> AgentSettings {
        try JSONDecoder().decode(AgentSettings.self, from: Data(json.utf8))
    }

    private func roundTrip(_ settings: AgentSettings) throws -> AgentSettings {
        try JSONDecoder().decode(AgentSettings.self, from: JSONEncoder().encode(settings))
    }

    @Test func everyProviderHasOneRowInAFixedOrder() {
        let rows = rows(.forNewVault)
        #expect(rows.map(\.choice.agentName) == ["Anthropic", "OpenAI", "Google Gemini", "Ollama"])
        #expect(rows.allSatisfy { !$0.isEnabled && !$0.isSwitchedOn })
    }

    @Test func aProviderWithoutAKeyCannotBeSwitchedOn() throws {
        let openAI = try row(.openAI, in: rows(.forNewVault))
        #expect(openAI.status == .keyMissing)
        #expect(!openAI.canToggle)
    }

    @Test func aSavedKeyShowsTheModelAndAllowsTheToggle() throws {
        let gemini = try row(.gemini, in: rows(.forNewVault, keys: [.gemini: .stored]))
        #expect(gemini.status == .keySaved(model: "model-gemini"))
        #expect(gemini.canToggle && !gemini.isEnabled)
    }

    @Test func aBrokenKeychainIsNotUsable() throws {
        let anthropic = try row(.anthropic, in: rows(AgentSettings(), keys: [.anthropic: .unavailable("no access")]))
        #expect(anthropic.status == .keychainUnavailable)
        #expect(!anthropic.canToggle && !anthropic.isEnabled)
    }

    @Test func ollamaNeedsNoKeyOnlyToAnswer() throws {
        let running = try row(.ollama, in: rows(.forNewVault, ollama: .running))
        #expect(running.status == .running && running.canToggle)
        let stopped = try row(.ollama, in: rows(.forNewVault, ollama: .notRunning))
        #expect(stopped.status == .notRunning && !stopped.canToggle)
        #expect(try row(.ollama, in: rows(.forNewVault, ollama: .unknown)).status == .checking)
    }

    @Test func aSwitchedOnAgentThatIsNotUsableShowsOff() throws {
        var settings = AgentSettings.forNewVault
        settings.disabledAgents = []
        let openAI = try row(.openAI, in: rows(settings))
        #expect(openAI.isSwitchedOn && !openAI.isEnabled && !openAI.canToggle)
        // Once the key is saved, the stored switch shows again.
        #expect(try row(.openAI, in: rows(settings, keys: [.openAI: .stored])).isEnabled)
        // While the key is still being asked, the stored switch shows.
        #expect(try row(.openAI, in: rows(settings, keys: [.openAI: .unknown])).isEnabled)
    }

    @Test func theToggleWritesOnlyAUsableAgentOn() async throws {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(.forNewVault), secrets: InMemorySecretStore())
        let missing = try row(.openAI, in: model.apiAgentRows(for: nil, ollama: .notRunning))
        model.setAPIAgent(missing, enabled: true)
        #expect(!model.settings.isAgentEnabled(AgentChoiceKey.api(.openAI)))
        #expect(await model.saveKey("sk-test", for: .openAI))
        let saved = try row(.openAI, in: model.apiAgentRows(for: nil, ollama: .notRunning))
        model.setAPIAgent(saved, enabled: true)
        #expect(model.settings.isAgentEnabled(AgentChoiceKey.api(.openAI)))
        model.setAPIAgent(saved, enabled: false)
        #expect(!model.settings.isAgentEnabled(AgentChoiceKey.api(.openAI)))
    }

    @Test func thePanelNamesEveryAgentWithAPI() {
        #expect(
            ProviderChoice.allCases.map(\.panelTitle) == [
                "Anthropic (API)", "OpenAI (API)", "Google Gemini (API)", "Ollama (API)",
            ])
    }

    // MARK: Older settings

    @Test func anExistingAnthropicKeyKeepsTheAgentOn() async throws {
        // Settings of an older version: no switch stored, so every provider was on.
        let older = try decode(#"{"model":"claude-sonnet-5-5"}"#)
        let secrets = InMemorySecretStore()
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(older), secrets: secrets)
        #expect(await model.saveKey("sk-ant-test", for: .anthropic))
        let anthropic = try row(.anthropic, in: model.apiAgentRows(for: nil, ollama: .notRunning))
        #expect(anthropic.status == .keySaved(model: "claude-sonnet-5-5"))
        #expect(anthropic.isEnabled)
    }

    @Test func anOllamaThatWasOnlyImplicitlyOnIsSwitchedOff() throws {
        let older = try decode(#"{"model":"claude-sonnet-5-5"}"#)
        #expect(!older.isAgentEnabled(AgentChoiceKey.api(.ollama)))
        #expect(older.isAgentEnabled(AgentChoiceKey.api(.anthropic)))
        // The first change of a switch writes the Ollama switch explicitly, and it reads the same after.
        var changed = older
        LegacyImplicitOllama.migrate(&changed)
        #expect(changed.disabledAgents.contains(AgentChoiceKey.api(.ollama)))
        #expect(try !roundTrip(changed).isAgentEnabled(AgentChoiceKey.api(.ollama)))
        LegacyImplicitOllama.migrate(&changed)
        #expect(changed.disabledAgents.filter { $0 == AgentChoiceKey.api(.ollama) }.count == 1)
        // Resolved once: switching it on later survives the next read, even with nothing set up.
        changed.disabledAgents.removeAll { $0 == AgentChoiceKey.api(.ollama) }
        #expect(try roundTrip(changed).isAgentEnabled(AgentChoiceKey.api(.ollama)))
    }

    @Test func anOllamaThatWasSetUpStaysOn() throws {
        let withModel = try decode(#"{"providerModels":{"ollama":"qwen3"}}"#)
        #expect(withModel.isAgentEnabled(AgentChoiceKey.api(.ollama)))
        let withAddress = try decode(#"{"ollamaURL":"http://127.0.0.1:11435"}"#)
        #expect(withAddress.isAgentEnabled(AgentChoiceKey.api(.ollama)))
        let asDefault = try decode(#"{"provider":"ollama"}"#)
        #expect(asDefault.isAgentEnabled(AgentChoiceKey.api(.ollama)))
        let switchedOff = try decode(#"{"disabledAgents":["api:ollama"],"providerModels":{"ollama":"qwen3"}}"#)
        #expect(!switchedOff.isAgentEnabled(AgentChoiceKey.api(.ollama)))
    }

    @Test func freshSettingsReadOllamaAsOffUntilSwitchedOn() throws {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        #expect(!model.settings.isAgentEnabled(AgentChoiceKey.api(.ollama)))
        let ollama = try row(.ollama, in: model.apiAgentRows(for: nil, ollama: .running))
        model.setAPIAgent(ollama, enabled: true)
        #expect(model.settings.isAgentEnabled(AgentChoiceKey.api(.ollama)))
        #expect(try roundTrip(model.settings).isAgentEnabled(AgentChoiceKey.api(.ollama)))
        // Switching another agent does not turn the implicit default back on or off.
        model.setAgent(AgentChoiceKey.api(.openAI), enabled: false)
        #expect(model.settings.isAgentEnabled(AgentChoiceKey.api(.ollama)))
    }
}
