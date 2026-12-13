import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What the diff of a change of an ACP agent means for the protection of the conversation (docs/16).
extension AgentPanelHistoryACPTests {
    @Test func theDiffOfAChangeCountsAsTextOfTheNoteAndIsNeverSaved() async throws {
        let setup = try await setup()
        let agent = ScriptedACPAgent([[.ownWrite(path: "Other.md", content: "# Other\n\nsecret replacement\n")]])
        let panel = panel(setup, agent)
        defer { finish(setup, panel) }
        #expect(await ask(panel, "Go"))
        #expect(await eventually { panel.entries.contains { if case .fileChange = $0.kind { true } else { false } } })
        // The note was not attached and not read: only its diff in the transcript holds its text.
        #expect(panel.conversation?.evidence.paths.contains("Other.md") == true)
        panel.saveHistoryNow()
        #expect(filesContaining("secret replacement", below: setup.history).isEmpty)
    }
}
