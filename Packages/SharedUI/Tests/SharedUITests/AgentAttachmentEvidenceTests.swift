import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

extension AgentPanelHistoryTests {
    /// The text of a file of the vault goes to the agent without a read event, so the conversation must know about it
    /// (docs/16): a note locked later closes the conversation that may quote it.
    @Test func aFileOfTheVaultThatWasAttachedIsRecordedAsEvidence() async throws {
        let setup = try await setup([[.text("Done.")]])
        defer { finish(setup) }
        let url = setup.session.vault.rootURL.appendingPathComponent("Public.md")
        let file = AgentFile(name: "Public.md", data: Data("text".utf8), source: url)
        #expect(setup.panel.beginTurn("Look", attached: AgentContext(files: [file]), retrying: nil))
        #expect(await eventually { !setup.panel.isRunning })
        setup.panel.saveHistoryNow()
        let evidence = try #require(try firstHeader(setup).evidence)
        #expect(evidence.paths == ["Public.md"])
    }
}
