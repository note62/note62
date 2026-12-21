import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// A conversation held with an extra copy of a known agent (`codex-2`), which the settings remove when they are read
/// (#1039), goes on with the copy that stayed, not as a conversation whose agent is gone.
extension AgentPanelHistoryTests {
    private func copyRecord(_ id: UUID, agent: String) -> ConversationRecord {
        let date = Date(timeIntervalSince1970: 1_000_000)
        return ConversationRecord(
            id: id, createdAt: date, updatedAt: date, title: "Old chat",
            agent: StoredAgent(backend: "acp", provider: nil, acpID: agent, name: "ChatGPT"),
            excludedFolders: [], acpSessionID: "old-session",
            entries: [Lossy(.user(text: "Hello", note: nil, selectionCharacters: nil))])
    }

    private func writeRecord(_ record: ConversationRecord, to setup: Setup) throws {
        try setup.panel.historyQueue.sync {
            try store(setup).writePlain(record, evidence: ConversationEvidence(), started: [])
        }
    }

    @Test func aConversationWithARemovedCopyOpensWithTheCopyThatStayed() async throws {
        let setup = try await setup([[.text("x")]])
        defer { finish(setup) }
        let preset = try #require(ACPAgentCommand.presets.first { $0.id == "codex" })
        setup.settings.update { $0.acpAgents = [ACPAgentSetting(preset: preset)] }
        let id = UUID()
        try writeRecord(copyRecord(id, agent: "codex-2"), to: setup)

        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.backend == .acp("codex"))
        #expect(!setup.panel.recipientGone)
    }

    @Test func aConversationWithAnUnknownAgentStillHasItsRecipientGone() async throws {
        let setup = try await setup([[.text("x")]])
        defer { finish(setup) }
        let preset = try #require(ACPAgentCommand.presets.first { $0.id == "codex" })
        setup.settings.update { $0.acpAgents = [ACPAgentSetting(preset: preset)] }
        let id = UUID()
        try writeRecord(copyRecord(id, agent: "custom-2"), to: setup)

        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.recipientGone)
    }
}
