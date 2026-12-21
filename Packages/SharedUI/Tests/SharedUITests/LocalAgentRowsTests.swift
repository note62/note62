import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

@MainActor
@Suite struct LocalAgentRowsTests {
    private func model() -> AgentSettingsModel {
        AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
    }

    /// Finds the programs named in `found` (in `/usr/local/bin`), nothing else.
    private func rows(
        _ settings: AgentSettings, found: Set<String> = [], detecting: Bool = false, sandboxed: Bool = false
    ) -> [LocalAgentRow] {
        LocalAgentRows.rows(settings: settings, detecting: detecting, sandboxed: sandboxed) { program in
            found.contains(program) ? URL(fileURLWithPath: "/usr/local/bin/\(program)") : nil
        }
    }

    private func decode(_ json: String) throws -> AgentSettings {
        try JSONDecoder().decode(AgentSettings.self, from: Data(json.utf8))
    }

    @Test func everyKnownAgentHasOneRowInAFixedOrder() {
        let rows = rows(AgentSettings())
        #expect(rows.map(\.title) == ["Claude", "ChatGPT", "Antigravity", "Copilot"])
        #expect(rows.allSatisfy { $0.isKnown && $0.stored == nil && !$0.isEnabled })
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func aFoundProgramShowsItsPathAndCanBeSwitchedOn() throws {
        let claude = try #require(rows(AgentSettings(), found: ["claude-agent-acp"]).first)
        #expect(claude.status == .found(path: "/usr/local/bin/claude-agent-acp"))
        #expect(claude.canToggle)
    }

    @Test func aProgramNotFoundCannotBeSwitchedOnButCanBeSwitchedOff() throws {
        let off = try #require(rows(AgentSettings()).first)
        #expect(off.status == .notFound(program: "claude-agent-acp"))
        #expect(!off.canToggle)

        let model = model()
        model.addACPAgent(preset: ACPAgentCommand.presets[0])
        let on = try #require(rows(model.settings).first)
        #expect(on.isEnabled)
        #expect(on.status == .notFound(program: "claude-agent-acp"))
        #expect(on.canToggle)
    }

    @Test func whileLookingAndInTheSandboxTheStatusSaysWhy() throws {
        #expect(try #require(rows(AgentSettings(), detecting: true).first).status == .looking)
        let sandboxed = try #require(rows(AgentSettings(), found: ["claude-agent-acp"], sandboxed: true).first)
        #expect(sandboxed.status == .unavailable)
        #expect(!sandboxed.canToggle)
    }

    @Test func switchingOnAddsTheAgentOnce() throws {
        let model = model()
        let claude = try #require(rows(model.settings, found: ["claude-agent-acp"]).first)
        model.setLocalAgent(claude, enabled: true)
        #expect(model.settings.acpAgents.map(\.id) == ["claude-code"])
        let after = try #require(rows(model.settings, found: ["claude-agent-acp"]).first)
        #expect(after.isEnabled)
        #expect(after.stored?.id == "claude-code")
        // Switching the same row on again does not add a second copy.
        model.setLocalAgent(after, enabled: true)
        model.setLocalAgent(claude, enabled: true)
        #expect(model.settings.acpAgents.count == 1)
        #expect(rows(model.settings).count == 4)
    }

    @Test func switchingOffKeepsTheSettings() throws {
        let model = model()
        let id = model.addACPAgent(preset: ACPAgentCommand.presets[1])
        var agent = try #require(model.acpAgent(id))
        agent.executable = "/opt/codex-acp"
        agent.environment = ["MODE": "fast"]
        model.updateACPAgent(agent)
        let row = try #require(rows(model.settings).first { $0.preset?.id == "codex" })
        model.setLocalAgent(row, enabled: false)

        let off = try #require(rows(model.settings).first { $0.preset?.id == "codex" })
        #expect(!off.isEnabled)
        #expect(off.stored?.executable == "/opt/codex-acp")
        #expect(off.stored?.environment == ["MODE": "fast"])
        model.setLocalAgent(off, enabled: true)
        #expect(try #require(rows(model.settings).first { $0.preset?.id == "codex" }).isEnabled)
    }

    @Test func editingAnAgentNeverAddedStoresItSwitchedOff() throws {
        let model = model()
        let copilot = try #require(rows(model.settings).last)
        let id = try #require(model.storedAgentID(of: copilot))
        #expect(id == "copilot")
        let row = try #require(rows(model.settings).last)
        #expect(row.stored?.id == "copilot")
        #expect(!row.isEnabled)
    }

    @Test func customAgentsFollowTheKnownOnes() throws {
        let model = model()
        let id = try #require(model.addCustomAgent(name: "Mine", command: "my-agent --acp \"a b\""))
        // The same program as a known agent is allowed for a custom agent.
        try #require(model.addCustomAgent(name: "", command: "claude-agent-acp --verbose"))
        #expect(model.addCustomAgent(name: "Empty", command: "  ") == nil)

        let rows = rows(model.settings, found: ["my-agent"])
        #expect(rows.count == 6)
        let custom = try #require(rows.first { $0.stored?.id == id })
        #expect(!custom.isKnown)
        #expect(custom.title == "Mine")
        #expect(custom.isEnabled)
        #expect(custom.setting.arguments == ["--acp", "a b"])
        #expect(custom.status == .found(path: "/usr/local/bin/my-agent"))
        #expect(rows[5].title == "claude-agent-acp")
        // The known Claude row stays empty: the custom agent is not taken for it.
        #expect(rows[0].stored == nil)
    }

    @Test func anExistingListKeepsItsAgentsAndSettings() throws {
        let settings = try decode(
            """
            {"acpAgents":[
            {"id":"custom","name":"Mine","executable":"my-agent"},
            {"id":"claude-code","name":"Claude","executable":"/opt/claude-agent-acp","environment":{"MODE":"x"},
             "secretVariables":["KEY"]},
            {"id":"claude-code-2","name":"Claude","executable":"claude-agent-acp"},
            {"id":"copilot-3","name":"Copilot","executable":"copilot","arguments":["--acp"]}],
            "disabledAgents":["acp:custom"]}
            """)
        let rows = rows(settings)
        #expect(rows.map(\.title) == ["Claude", "ChatGPT", "Antigravity", "Copilot", "Mine"])
        #expect(rows[0].stored?.id == "claude-code")
        #expect(rows[0].stored?.environment == ["MODE": "x"])
        #expect(rows[0].stored?.secretVariables == ["KEY"])
        #expect(rows[0].isEnabled)
        // A copy of a preset made in another scope is still that agent.
        #expect(rows[3].stored?.id == "copilot-3")
        #expect(rows[3].isEnabled)
        #expect(!rows[4].isEnabled)
    }

    @Test func extraCopiesOfAKnownAgentAreRemovedWhenTheSettingsAreRead() throws {
        let settings = try decode(
            """
            {"acpAgents":[
            {"id":"codex-2","name":"ChatGPT","executable":"codex-acp"},
            {"id":"codex","name":"ChatGPT","executable":"/opt/codex-acp"},
            {"id":"codex-3","name":"ChatGPT","executable":"codex-acp"},
            {"id":"custom","name":"Mine","executable":"codex-acp"}],
            "defaultAgentID":"codex-2","disabledAgents":["acp:codex-3","acp:custom"],
            "acpChoices":{"codex-2":{"model":"x"},"codex":{"model":"y"}}}
            """)
        // The agent with the ID of the preset stays with its settings; a custom agent with the same program stays.
        #expect(settings.acpAgents.map(\.id) == ["codex", "custom"])
        #expect(settings.acpAgents.first?.executable == "/opt/codex-acp")
        #expect(settings.legacyDefaultAgentID == "codex")
        #expect(settings.disabledAgents == ["acp:custom"])
        #expect(settings.acpChoices == ["codex": ["model": "y"]])
        var again = settings
        LegacyPresetCopies.migrate(&again)
        #expect(again == settings)
    }

    @Test func aSecondCopyAtRuntimeIsACustomRowNotASecondKnownOne() {
        var settings = AgentSettings()
        settings.acpAgents = [
            ACPAgentSetting(id: "claude-code", name: "Claude", executable: "claude-agent-acp"),
            ACPAgentSetting(id: "claude-code-2", name: "Claude", executable: "claude-agent-acp"),
        ]
        let rows = rows(settings)
        #expect(rows.count == 5)
        #expect(rows[0].stored?.id == "claude-code")
        #expect(rows[4].stored?.id == "claude-code-2")
        #expect(!rows[4].isKnown)
    }

    @Test func onlyNumberedCopiesOfAPresetAreThatPreset() {
        #expect(LocalAgentRows.presetID(of: "codex") == "codex")
        #expect(LocalAgentRows.presetID(of: "codex-2") == "codex")
        #expect(LocalAgentRows.presetID(of: "codex-x") == nil)
        #expect(LocalAgentRows.presetID(of: "custom-2") == nil)
    }

    @Test func aCopyOfAPresetIsRenamedToo() throws {
        let settings = try decode(
            """
            {"acpAgents":[{"id":"antigravity-2","name":"Gemini","executable":"agy","arguments":["acp"]}]}
            """)
        #expect(settings.acpAgents.map(\.name) == ["Antigravity"])
    }
}
