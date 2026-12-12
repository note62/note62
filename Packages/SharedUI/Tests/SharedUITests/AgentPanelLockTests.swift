import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A note protected with a password after the agent read it ends the conversation (docs/16, docs/08).
@MainActor
@Suite struct AgentPanelLockTests {
    private func panel(_ session: VaultSession) -> AgentPanelModel {
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        return AgentPanelModel(
            session: session, settings: settings, acpLauncher: { _, _ in throw ACPError.launchFailed("not used") },
            isSandboxed: false, mcpServers: { _ in [] })
    }

    @Test func lockingANoteTheAgentQuotedStartsANewConversation() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let panel = panel(session)
        defer { panel.shutdown() }
        panel.append(.user(text: "What is in Secret?", note: nil, selectionCharacters: nil))
        panel.append(.assistant(text: "It says the wifi password."))
        panel.applySettings()
        #expect(panel.entries.count == 2)

        try await session.lockNote("Secret.md")
        panel.applySettings()
        #expect(panel.entries.map(\.kind) == [.notice(.notesProtected)])
        panel.selectBackend(.onDevice)
        #expect(panel.handoff.isEmpty)
    }

    @Test func lockingAndUnlockingTheSessionKeepsTheConversation() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        let panel = panel(session)
        defer { panel.shutdown() }
        panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        panel.append(.assistant(text: "Hi."))
        session.lockNotes()
        panel.applySettings()
        #expect(panel.entries.count == 2)
    }
}
