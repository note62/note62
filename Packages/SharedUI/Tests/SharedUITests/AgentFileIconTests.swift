import IconKit
import Testing

@testable import SharedUI

/// #1024: the tree shows the agent icon for `AGENTS.md` and `CLAUDE.md`.
@Suite struct AgentFileIconTests {
    private func item(_ name: String) -> TreeItem {
        TreeItem(id: name, name: name, kind: .note)
    }

    @Test func agentFilesGetTheAgentIcon() {
        #expect(item("AGENTS.md").noteIcon == .agent)
        #expect(item("CLAUDE.md").noteIcon == .agent)
        #expect(item("Plan.md").noteIcon == .note)
        #expect(item("claude-notes.md").noteIcon == .note)
    }

    @Test func aLockedAgentFileKeepsTheLock() {
        #expect(item("AGENTS.md.n62lock").noteIcon == .lock)
        #expect(item("CLAUDE.md.n62lock").noteIcon == .lock)
    }

    @Test func claudeMdIsNotTheRulesOfTheVault() {
        #expect(!item("CLAUDE.md").isAgentInstructions)
        #expect(item("AGENTS.md").isAgentInstructions)
    }

    @Test func aFolderNamedLikeAnAgentFileIsNotOne() {
        #expect(!TreeItem(id: "CLAUDE.md", name: "CLAUDE.md", kind: .folder).isAgentFile)
    }
}
