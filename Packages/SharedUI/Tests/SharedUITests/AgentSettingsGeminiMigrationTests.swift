import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

@Suite struct AgentSettingsGeminiMigrationTests {
    private let oldPresetJSON = """
        {"id":"gemini","name":"Gemini CLI","executable":"gemini","arguments":["--experimental-acp"]}
        """

    private func decode(_ json: String) throws -> AgentSettings {
        try JSONDecoder().decode(AgentSettings.self, from: Data(json.utf8))
    }

    private func antigravity() throws -> ACPAgentSetting {
        ACPAgentSetting(preset: try #require(ACPAgentCommand.presets.first { $0.id == "antigravity" }))
    }

    @Test func anUnchangedGeminiPresetBecomesAntigravity() throws {
        let settings = try decode(
            """
            {"acpAgents":[\(oldPresetJSON)],"defaultAgentID":"gemini","disabledAgents":["acp:gemini","device"]}
            """)
        let expected = try antigravity()
        #expect(settings.acpAgents == [expected])
        #expect(expected.executable == "agy" && expected.arguments == ["acp"])
        #expect(settings.defaultAgentID == "antigravity")
        #expect(settings.disabledAgents == ["device", "acp:antigravity"])
    }

    @Test func otherAgentsAndTheirPositionStay() throws {
        let settings = try decode(
            """
            {"acpAgents":[{"id":"codex","name":"Codex","executable":"codex-acp"},\(oldPresetJSON)],
            "defaultAgentID":"codex"}
            """)
        #expect(settings.acpAgents.map(\.id) == ["codex", "antigravity"])
        #expect(settings.defaultAgentID == "codex")
    }

    @Test func aHandEditedGeminiRecordStays() throws {
        let settings = try decode(
            """
            {"acpAgents":[{"id":"gemini","name":"Gemini CLI","executable":"/opt/gemini",
            "arguments":["--experimental-acp"]}],"defaultAgentID":"gemini","disabledAgents":["acp:gemini"]}
            """)
        #expect(settings.acpAgents.map(\.id) == ["gemini"])
        #expect(settings.acpAgents.first?.executable == "/opt/gemini")
        #expect(settings.defaultAgentID == "gemini")
        #expect(settings.disabledAgents == ["acp:gemini"])
    }

    @Test func aGeminiRecordWithVariablesStays() throws {
        let settings = try decode(
            """
            {"acpAgents":[{"id":"gemini","name":"Gemini CLI","executable":"gemini",
            "arguments":["--experimental-acp"],"secretVariables":["GEMINI_API_KEY"]}]}
            """)
        #expect(settings.acpAgents.first?.id == "gemini")
    }

    @Test func theMigrationIsIdempotent() throws {
        let first = try decode(
            "{\"acpAgents\":[\(oldPresetJSON)],\"defaultAgentID\":\"gemini\"}")
        let again = try JSONDecoder().decode(AgentSettings.self, from: try JSONEncoder().encode(first))
        #expect(again == first)
        var third = again
        LegacyGeminiPreset.migrate(&third)
        #expect(third == first)
    }

    @Test func anExistingAntigravityAgentIsNotDuplicated() throws {
        let settings = try decode(
            """
            {"acpAgents":[{"id":"antigravity","name":"Mine","executable":"agy","arguments":["acp","-x"]},
            \(oldPresetJSON)],"defaultAgentID":"gemini"}
            """)
        #expect(settings.acpAgents.map(\.id) == ["antigravity"])
        #expect(settings.acpAgents.first?.name == "Mine")
        #expect(settings.defaultAgentID == "antigravity")
    }

    @MainActor
    @Test func globalAndVaultSettingsAreBothConverted() throws {
        let suite = "n62-gemini-migration-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = UUID()
        let json = "{\"acpAgents\":[\(oldPresetJSON)],\"defaultAgentID\":\"gemini\"}"
        defaults.set(Data(json.utf8), forKey: "agentSettings")
        let own = """
            {"acpAgents":[{"id":"gemini","name":"Gemini CLI","executable":"/opt/gemini",
            "arguments":["--experimental-acp"]}],"defaultAgentID":"gemini"}
            """
        defaults.set(Data(own.utf8), forKey: "agentSettings.vault.\(vault.uuidString.lowercased())")
        let store = UserDefaultsAgentSettingsStore(defaults: defaults)

        #expect(store.load().acpAgents.map(\.id) == ["antigravity"])
        #expect(store.load().defaultAgentID == "antigravity")
        // The vault with its own, edited record keeps it.
        #expect(store.loadOverride(for: vault)?.acpAgents.first?.executable == "/opt/gemini")
        #expect(store.loadOverride(for: vault)?.defaultAgentID == "gemini")

        // A vault that kept the unchanged preset is converted as well.
        let other = UUID()
        defaults.set(Data(json.utf8), forKey: "agentSettings.vault.\(other.uuidString.lowercased())")
        #expect(store.loadOverride(for: other)?.acpAgents.map(\.id) == ["antigravity"])
        #expect(store.loadOverride(for: other)?.defaultAgentID == "antigravity")
    }
}
