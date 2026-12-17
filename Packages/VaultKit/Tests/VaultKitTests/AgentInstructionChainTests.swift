import Foundation
import Testing

@testable import VaultKit

@Suite("AGENTS.md chain of a folder")
struct AgentInstructionChainTests {
    @Test func aNoteBelongsToItsFolderAndAnythingElseIsAFolder() {
        #expect(AgentInstructionChain.folder(forPath: "Projects/Plan.md") == "Projects")
        #expect(AgentInstructionChain.folder(forPath: "Plan.md") == "")
        #expect(AgentInstructionChain.folder(forPath: "Projects/A/") == "Projects/A")
        #expect(AgentInstructionChain.folder(forPath: "") == "")
    }

    @Test func theCandidatesGoFromTheRootToTheFolder() {
        #expect(AgentInstructionChain.candidates(forFolder: "") == ["AGENTS.md"])
        #expect(
            AgentInstructionChain.candidates(forFolder: "Projects/A")
                == ["AGENTS.md", "Projects/AGENTS.md", "Projects/A/AGENTS.md"])
    }

    @Test func existingFilesComeRootFirstAndEmptyOrLockedOnesAreLeftOut() throws {
        try withVault { vault, folder in
            try folder.write("AGENTS.md", "\u{FEFF}Root rule\n")
            try folder.write("Projects/AGENTS.md", "  \n")
            try folder.write("Projects/A/AGENTS.md", "Nearest rule\n")
            try folder.write("Projects/A/B/AGENTS.md", "N62LOCK 1\nsecret")
            let entries = AgentInstructionChain.load(vault: vault, folder: "Projects/A/B") { _ in true }
            #expect(entries.map(\.path) == ["AGENTS.md", "Projects/A/AGENTS.md"])
            #expect(entries.first?.text == "Root rule\n")
        }
    }

    @Test func theCallerDecidesWhichFilesMayBePassedOn() throws {
        try withVault { vault, folder in
            try folder.write("AGENTS.md", "Root")
            try folder.write("Private/AGENTS.md", "Private rule")
            let entries = AgentInstructionChain.load(vault: vault, folder: "Private") { !$0.hasPrefix("Private") }
            #expect(entries.map(\.path) == ["AGENTS.md"])
        }
    }

    @Test func aSingleRootFileIsNotHeadedButSeveralAre() {
        let root = AgentInstructionChain.Entry(path: "AGENTS.md", text: "Root")
        let near = AgentInstructionChain.Entry(path: "A/AGENTS.md", text: "Near")
        #expect(AgentInstructionChain.combined([root], limit: 100).text == "Root")
        let both = AgentInstructionChain.combined([root, near], limit: 100)
        #expect(both.text == "## AGENTS.md\n\nRoot\n\n## A/AGENTS.md\n\nNear")
        #expect(!both.truncated)
    }

    @Test func aLongChainKeepsTheNearestFilesAndSaysItWasCut() {
        let far = AgentInstructionChain.Entry(path: "AGENTS.md", text: String(repeating: "x", count: 500))
        let near = AgentInstructionChain.Entry(path: "A/AGENTS.md", text: "Near")
        let result = AgentInstructionChain.combined([far, near], limit: 100)
        #expect(result.truncated)
        #expect(result.text == "## A/AGENTS.md\n\nNear")
        #expect(result.totalCharacters > 500)
        #expect(AgentInstructionChain.combined([far], limit: 100).text.count == 100)
    }
}
