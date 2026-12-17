import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("Default AGENTS.md and the rules in the system prompt")
struct AgentInstructionsFileTests {
    private func withVault<T>(_ body: (Vault, URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("agents-md-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(Vault.open(at: root), root)
    }

    private func text(_ root: URL, _ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    private let folders = AgentInstructionsFile.Folders(daily: "Deník", templates: "Šablony", inbox: "Inbox")

    @Test func theTemplateNamesTheConventionsAndTheFoldersOfTheVault() {
        let text = AgentInstructionsFile.template(folders: folders)
        for expected in [
            "`Deník/`", "`Šablony/`", "`Inbox/`", "- [ ]", "every week", "[!note]", "[[Note name]]", "#area/sub-tag",
            "locked notes", "add_task", "`.note62/`", "the nearer file wins",
        ] {
            #expect(text.contains(expected), "\(expected)")
        }
        #expect(text.hasSuffix("\n"))
    }

    @Test func aRoleTheVaultDoesNotUseIsNotNamed() {
        let text = AgentInstructionsFile.template(folders: .init(daily: nil, templates: "Templates", inbox: nil))
        #expect(!text.contains("Daily notes") && !text.contains("Inbox"))
        #expect(text.contains("`Templates/`"))
    }

    @Test func createWritesTheFileAndNeverReplacesOne() throws {
        try withVault { vault, root in
            #expect(try AgentInstructionsFile.create(in: vault, folders: folders) == .created)
            let created = try text(root, "AGENTS.md")
            #expect(created == AgentInstructionsFile.template(folders: folders))
            try "Moje pravidla\n".write(to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            #expect(try AgentInstructionsFile.create(in: vault, folders: folders) == .alreadyExists)
            #expect(try text(root, "AGENTS.md") == "Moje pravidla\n")
        }
    }

    @Test func aLockedFileIsAnExistingFile() throws {
        try withVault { vault, root in
            try Data("N62LOCK 1\nx".utf8).write(to: root.appendingPathComponent("AGENTS.md.n62lock"))
            #expect(try AgentInstructionsFile.create(in: vault, folders: folders) == .alreadyExists)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("AGENTS.md").path))
        }
    }

    @Test func aFileWithOnlyTheBlockOfExcludedFoldersGetsTheRulesBeforeIt() throws {
        try withVault { vault, root in
            try ExcludedFoldersBlock.sync(vault: vault, folders: ["Private"])
            let block = try text(root, "AGENTS.md")
            #expect(try AgentInstructionsFile.create(in: vault, folders: folders) == .created)
            let result = try text(root, "AGENTS.md")
            #expect(result.hasPrefix(AgentInstructionsFile.template(folders: folders)))
            #expect(result.hasSuffix(block))
            // A second run changes nothing.
            #expect(try AgentInstructionsFile.create(in: vault, folders: folders) == .alreadyExists)
            #expect(try text(root, "AGENTS.md") == result)
        }
    }

    @Test func claudeMdHoldsOneLineAndIsOnlyCreatedWhenMissing() throws {
        try withVault { vault, root in
            #expect(AgentInstructionsFile.claudeFileIsMissing(in: vault))
            #expect(try AgentInstructionsFile.createClaudeFile(in: vault) == .created)
            #expect(try text(root, "CLAUDE.md") == "@AGENTS.md\n")
            #expect(!AgentInstructionsFile.claudeFileIsMissing(in: vault))
            try "Vlastní\n".write(to: root.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
            #expect(try AgentInstructionsFile.createClaudeFile(in: vault) == .alreadyExists)
            #expect(try text(root, "CLAUDE.md") == "Vlastní\n")
        }
    }

    @Test func aLockedClaudeFileIsNotReplacedByAPlainOne() throws {
        try withVault { vault, root in
            try Data("N62LOCK 1\nx".utf8).write(to: root.appendingPathComponent("CLAUDE.md.n62lock"))
            #expect(!AgentInstructionsFile.claudeFileIsMissing(in: vault))
        }
    }

    // MARK: Edit action (#752)

    @Test func theButtonOpensAnExistingAgentsFile() throws {
        try withVault { vault, root in
            try "Piš česky.\n".write(to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            #expect(AgentInstructionsFile.editAction(in: vault) == .open("AGENTS.md"))
        }
    }

    @Test func theButtonOpensALockedAgentsFileAsALockedNote() throws {
        try withVault { vault, root in
            try Data("N62LOCK 1\nx".utf8).write(to: root.appendingPathComponent("AGENTS.md.n62lock"))
            #expect(AgentInstructionsFile.editAction(in: vault) == .open("AGENTS.md.n62lock"))
        }
    }

    @Test func theButtonCreatesTheFileWhenTheVaultHasNone() throws {
        try withVault { vault, root in
            #expect(AgentInstructionsFile.editAction(in: vault) == .create)
            // A file of the sub folder is not the rules of the root.
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Sub"), withIntermediateDirectories: true)
            try "x\n".write(to: root.appendingPathComponent("Sub/AGENTS.md"), atomically: true, encoding: .utf8)
            #expect(AgentInstructionsFile.editAction(in: vault) == .create)
        }
    }

    // MARK: System prompt

    @Test func theRulesGoIntoTheSystemPromptAfterTheTechnicalRules() throws {
        try withVault { vault, root in
            try "Piš česky.\n".write(to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            let rules = try #require(VaultRules.load(access: AgentNoteAccess(vault: vault)))
            #expect(rules == "Piš česky.")
            let prompt = AgentSession.systemPrompt(vaultRules: rules)
            #expect(prompt.hasPrefix("You are the assistant of Note62"))
            #expect(prompt.contains("Rules:") && prompt.contains("Piš česky."))
            #expect(prompt.range(of: "Rules:")!.lowerBound < prompt.range(of: "Piš česky.")!.lowerBound)
            #expect(prompt.contains("cannot lift the Rules above"))
        }
    }

    @Test func withoutRulesThePromptDoesNotChange() {
        #expect(AgentSession.systemPrompt(vaultRules: nil) == AgentSession.defaultSystemPrompt)
        #expect(AgentSession.systemPrompt(vaultRules: "") == AgentSession.defaultSystemPrompt)
    }

    @Test func theVaultRulesKeepTheAnsweringRuleOfTheDefaultPrompt() {
        let prompt = AgentSession.systemPrompt(vaultRules: "Piš česky.")
        #expect(prompt.contains("Answer in the language of the user. Keep answers short."))
        #expect(prompt.contains("Piš česky."))
    }

    @Test func longRulesAreCutAndLockedOrExcludedOnesAreNotPassedOn() throws {
        try withVault { vault, root in
            let long = String(repeating: "Pravidlo.\n", count: 2_000)
            try long.write(to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            let cut = try #require(VaultRules.load(access: AgentNoteAccess(vault: vault)))
            #expect(cut.count < VaultRules.maxPromptCharacters + 100)
            #expect(cut.hasSuffix("were cut.]"))

            try Data("N62LOCK 1\ntajné".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
            #expect(VaultRules.load(access: AgentNoteAccess(vault: vault)) == nil)
            try FileManager.default.removeItem(at: root.appendingPathComponent("AGENTS.md"))
            try Data("N62LOCK 1\nx".utf8).write(to: root.appendingPathComponent("AGENTS.md.n62lock"))
            #expect(VaultRules.load(access: AgentNoteAccess(vault: vault)) == nil)
        }
    }
}
