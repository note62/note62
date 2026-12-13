import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// A conversation held with the old Gemini CLI preset goes on with Antigravity once the settings converted the
/// preset (#384), and never silently with another provider.
extension AgentPanelHistoryTests {
    private func geminiRecord(_ id: UUID) -> ConversationRecord {
        let date = Date(timeIntervalSince1970: 1_000_000)
        return ConversationRecord(
            id: id, createdAt: date, updatedAt: date, title: "Old chat",
            agent: StoredAgent(backend: "acp", provider: nil, acpID: "gemini", name: "Gemini CLI"),
            excludedFolders: [], acpSessionID: "old-session",
            entries: [Lossy(.user(text: "Hello", note: nil, selectionCharacters: nil))])
    }

    private func write(_ record: ConversationRecord, to setup: Setup) throws {
        try setup.panel.historyQueue.sync {
            try store(setup).writePlain(record, evidence: ConversationEvidence(), started: [])
        }
    }

    @Test func aConversationWithTheOldPresetOpensWithAntigravity() async throws {
        let setup = try await setup([[.text("x")]])
        defer { finish(setup) }
        let preset = try #require(ACPAgentCommand.presets.first { $0.id == "antigravity" })
        setup.settings.update { $0.acpAgents = [ACPAgentSetting(preset: preset)] }
        let id = UUID()
        try write(geminiRecord(id), to: setup)

        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.backend == .acp("antigravity"))
        // The session belonged to another agent: it is not resumed.
        #expect(setup.panel.conversation?.acpResume == nil)

        // Opening it again gives the same result.
        setup.panel.newConversation()
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.backend == .acp("antigravity"))
    }

    @Test func aHandEditedGeminiAgentKeepsItsConversation() async throws {
        let setup = try await setup([[.text("x")]])
        defer { finish(setup) }
        let preset = try #require(ACPAgentCommand.presets.first { $0.id == "antigravity" })
        let mine = ACPAgentSetting(id: "gemini", name: "Gemini CLI", executable: "/opt/gemini")
        setup.settings.update { $0.acpAgents = [mine, ACPAgentSetting(preset: preset)] }
        let id = UUID()
        try write(geminiRecord(id), to: setup)

        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.backend == .acp("gemini"))
        #expect(setup.panel.conversation?.acpResume == "old-session")
    }
}
