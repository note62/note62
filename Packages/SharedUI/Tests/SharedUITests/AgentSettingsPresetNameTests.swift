import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

@Suite struct AgentSettingsPresetNameTests {
    private func decode(_ json: String) throws -> AgentSettings {
        try JSONDecoder().decode(AgentSettings.self, from: Data(json.utf8))
    }

    @Test func presetsUseTheNamesPeopleKnow() {
        #expect(ACPAgentCommand.presets.map(\.name) == ["Claude", "ChatGPT", "Antigravity", "Copilot"])
    }

    @Test func unchangedOldNamesFollowThePresets() throws {
        let settings = try decode(
            """
            {"acpAgents":[{"id":"claude-code","name":"Claude Code","executable":"claude-agent-acp"},
            {"id":"codex","name":"Codex","executable":"codex-acp"},
            {"id":"antigravity","name":"Gemini","executable":"agy","arguments":["acp"]},
            {"id":"copilot","name":"GitHub Copilot CLI","executable":"copilot","arguments":["--acp"]}]}
            """)
        #expect(settings.acpAgents.map(\.name) == ["Claude", "ChatGPT", "Antigravity", "Copilot"])
        #expect(settings.acpAgents.map(\.executable) == ["claude-agent-acp", "codex-acp", "agy", "copilot"])
    }

    @Test func aNameThePersonChoseStays() throws {
        let settings = try decode(
            """
            {"acpAgents":[{"id":"codex","name":"Work Codex","executable":"codex-acp"},
            {"id":"custom-1","name":"Codex","executable":"my-codex"}]}
            """)
        #expect(settings.acpAgents.map(\.name) == ["Work Codex", "Codex"])
    }

    @Test func renamingTwiceChangesNothing() throws {
        var settings = try decode(
            """
            {"acpAgents":[{"id":"claude-code","name":"Claude Code","executable":"claude-agent-acp"}]}
            """)
        let once = settings
        LegacyPresetNames.migrate(&settings)
        #expect(settings == once)
    }
}
