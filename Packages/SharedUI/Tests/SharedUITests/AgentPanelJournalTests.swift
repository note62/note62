import Foundation
import Testing
import VaultKit

@testable import SharedUI

extension AgentPanelHistoryTests {
    /// A step of the agent names nothing of a journal closed to it (ADR 0015), also when the switch turns off while
    /// the panel is open.
    @Test func aStepDoesNotShowAJournalClosedToAgents() async throws {
        let setup = try await setup([[.text("Hello.")]])
        defer { finish(setup) }
        let store = JournalStore(vault: setup.session.vault)
        try store.create(JournalSettings(path: "Trip", agents: true), forbidding: [])
        let open = setup.panel.stepVisibility()
        #expect(!open.isHidden("Trip/2026-12-29.md"))

        try store.save(JournalSettings(path: "Trip", agents: false))
        let closed = setup.panel.stepVisibility()
        #expect(closed.isHidden("Trip/2026-12-29.md"))
        #expect(closed.isHiddenFolder("Trip"))
        #expect(closed.protectedNames.contains { VaultPath.folded($0) == VaultPath.folded("Trip") })
        #expect(!open.protectedNames.contains { VaultPath.folded($0) == VaultPath.folded("Trip") })
    }
}
