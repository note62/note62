import Foundation
import IconKit
import Testing
import VaultKit

@testable import SharedUI

/// #683, part B: what the tree and the agent panel show about the rules of the vault (`AGENTS.md`).
@Suite struct AgentInstructionsVisibilityTests {
    private func tree(_ folder: TempFolder) throws -> TreeItem {
        let vault = try Vault.open(at: folder.url)
        return try #require(vault.scan().root.map { TreeItem(node: $0) })
    }

    @Test func aNoteNamedAgentsMdIsTheRulesInEveryFolder() throws {
        let folder = try TempFolder()
        try folder.write("AGENTS.md", "Root")
        try folder.write("Projects/AGENTS.md", "Projects")
        try folder.write("Projects/Plan.md", "Plan")
        try folder.write("Projects/agents-notes.md", "Other")
        let root = try tree(folder)
        #expect(root.item(at: "AGENTS.md")?.isAgentInstructions == true)
        #expect(root.item(at: "Projects/AGENTS.md")?.isAgentInstructions == true)
        #expect(root.item(at: "Projects/Plan.md")?.isAgentInstructions == false)
        #expect(root.item(at: "Projects/agents-notes.md")?.isAgentInstructions == false)
    }

    @Test func aLockedFileAndAFolderOfThatNameAreNotTheRules() throws {
        let folder = try TempFolder()
        try folder.write("AGENTS.md.n62lock", "N62LOCK 1\nsecret")
        try folder.write("Sub/AGENTS.md/Note.md", "Inside")
        let root = try tree(folder)
        let locked = try #require(root.item(at: "AGENTS.md.n62lock"))
        #expect(locked.isLocked && !locked.isAgentInstructions)
        #expect(root.item(at: "Sub/AGENTS.md")?.isAgentInstructions == false)
    }

    @Test func theRulesHaveAnIconOfTheirOwnFromLucide() {
        #expect(AppIcon.agentInstructions.rawValue == "scroll-text")
        #expect(AppIcon.agentInstructions != .note && AppIcon.agentInstructions != .agent)
    }

    @MainActor @Test func theSessionKnowsWhetherTheVaultHasRules() async throws {
        let without = try TempFolder()
        try without.write("Note.md", "x")
        let first = try await makeLockSession(without, services: lockServices())
        defer { first.stop() }
        #expect(!first.hasAgentInstructions)

        let locked = try TempFolder()
        try locked.write("AGENTS.md.n62lock", "N62LOCK 1\nsecret")
        let second = try await makeLockSession(locked, services: lockServices())
        defer { second.stop() }
        #expect(!second.hasAgentInstructions)

        let with = try TempFolder()
        try with.write("AGENTS.md", "Rules")
        let third = try await makeLockSession(with, services: lockServices())
        defer { third.stop() }
        #expect(third.hasAgentInstructions)
        #expect(VaultSession.agentInstructionsPath == "AGENTS.md")
    }
}
