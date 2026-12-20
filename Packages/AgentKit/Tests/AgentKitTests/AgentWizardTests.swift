import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("Wizard of AGENTS.md")
struct AgentWizardTests {
    private func withVault<T>(_ body: (Vault, URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("agents-wizard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(Vault.open(at: root), root)
    }

    private func text(_ root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent("AGENTS.md"), encoding: .utf8)
    }

    private func put(_ text: String, _ root: URL, _ name: String = "AGENTS.md") throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private let folders = AgentInstructionsFile.Folders(daily: nil, templates: "Templates", inbox: nil)
    private let sample = AgentWizardAnswers(
        name: "Ema", selfReference: .feminine, tone: .friendly, address: .formal, replyLanguage: .user,
        confirmDestructive: true, changeOnlyWhenAsked: false, protectedFolders: ["Archiv", "Soukromé/Deník"],
        useNote62Tools: true)

    @Test func theBlockHasMarkersAndTheAnswersInCzech() {
        let block = AgentWizard.block(answers: sample, language: .czech)
        #expect(block.hasPrefix(AgentWizard.startMarker) && block.hasSuffix(AgentWizard.endMarker))
        for expected in [
            "Jmenuješ se „Ema“", "ženském rodě", "přátelsky", "Mně vykej", "jazykem, kterým píšu", "po mém potvrzení",
            "nástroje Note62", "`Archiv`", "`Soukromé/Deník`", "ne technický zámek",
        ] {
            #expect(block.contains(expected), "\(expected)")
        }
        #expect(!block.contains("Poznámky neměň"))
    }

    @Test func theBlockIsInEnglishToo() {
        let block = AgentWizard.block(answers: AgentWizardAnswers(), language: .english)
        for expected in ["gender-neutral", "briefly", "informally", "Answer in English", "not a technical lock"] {
            #expect(block.contains(expected), "\(expected)")
        }
        #expect(!block.contains("Your name"))
    }

    @Test func languageComesFromTheCode() {
        #expect(AgentWizardLanguage(code: "cs") == .czech)
        #expect(AgentWizardLanguage(code: "cs-CZ") == .czech)
        #expect(AgentWizardLanguage(code: "en") == .english)
        #expect(AgentWizardLanguage(code: nil) == .english)
    }

    @Test func answersReadBackFromTheMarker() {
        let text = "Moje\n\n" + AgentWizard.block(answers: sample, language: .czech) + "\n\nKonec\n"
        #expect(AgentWizard.answers(in: text) == sample)
        #expect(AgentWizard.answers(in: "bez bloku") == nil)
    }

    @Test func textThatWouldCloseAnHTMLCommentSurvives() {
        let tricky = AgentWizardAnswers(name: "a --> <b> \"c\"\nd", protectedFolders: ["x -->y"])
        let text = AgentWizard.block(answers: tricky, language: .english)
        #expect(AgentWizard.answers(in: text) == tricky)
        #expect(!text.contains("\nd"))
        #expect(text.components(separatedBy: "-->").count == 6)  // three markers/comments, the name and the folder
    }

    @Test func createWritesTheBlockAndTheConventions() throws {
        try withVault { vault, root in
            let outcome = try AgentWizard.write(
                in: vault, answers: sample, language: .english, folders: folders, allowAppend: false)
            #expect(outcome == .created)
            let created = try text(root)
            #expect(created.hasPrefix(AgentWizard.startMarker))
            #expect(created.contains("## Markdown conventions") && created.contains("## Tasks"))
            #expect(!created.contains("Change only what you were asked to change"))
            #expect(created.contains("Keep the rest of a note exactly as it is when you edit it."))
            #expect(AgentWizard.answers(in: created) == sample)
        }
    }

    @Test func theWizardLeavesNoClaudeMdAndKeepsAnExistingOne() throws {
        try withVault { vault, root in
            let claude = root.appendingPathComponent("CLAUDE.md")
            _ = try AgentWizard.write(
                in: vault, answers: sample, language: .english, folders: folders, allowAppend: false)
            #expect(!FileManager.default.fileExists(atPath: claude.path))
            try put("Vlastní\n", root, "CLAUDE.md")
            _ = try AgentWizard.write(
                in: vault, answers: sample, language: .english, folders: folders, allowAppend: true)
            #expect(try String(contentsOf: claude, encoding: .utf8) == "Vlastní\n")
        }
    }

    @Test func anExistingBlockIsReplacedAndTheRestStaysByteForByte() throws {
        try withVault { vault, root in
            let old =
                "# Moje\n\nRuční text.\n\n" + AgentWizard.block(answers: AgentWizardAnswers(), language: .czech)
                + "\n\n## Ruční část\n\nCoś\n"
            try put(old, root)
            let outcome = try AgentWizard.write(
                in: vault, answers: sample, language: .czech, folders: folders, allowAppend: false)
            #expect(outcome == .updated)
            let updated = try text(root)
            #expect(updated.hasPrefix("# Moje\n\nRuční text.\n\n"))
            #expect(updated.hasSuffix("\n\n## Ruční část\n\nCoś\n"))
            #expect(AgentWizard.answers(in: updated) == sample)
            #expect(updated.components(separatedBy: AgentWizard.startMarker).count == 2)
        }
    }

    @Test func aForeignFileIsNotChangedWithoutConfirmation() throws {
        try withVault { vault, root in
            try put("Moje pravidla\n", root)
            let first = try AgentWizard.write(
                in: vault, answers: sample, language: .czech, folders: folders, allowAppend: false)
            #expect(first == .needsConfirmation)
            #expect(try text(root) == "Moje pravidla\n")
            let second = try AgentWizard.write(
                in: vault, answers: sample, language: .czech, folders: folders, allowAppend: true)
            #expect(second == .updated)
            let appended = try text(root)
            #expect(appended.hasPrefix("Moje pravidla\n\n" + AgentWizard.startMarker))
            #expect(AgentWizard.answers(in: appended) == sample)
        }
    }

    @Test func lockedAndDamagedFilesAreLeftAlone() throws {
        try withVault { vault, root in
            try put("x", root, "AGENTS.md.n62lock")
            #expect(
                try AgentWizard.write(in: vault, answers: sample, language: .czech, folders: folders, allowAppend: true)
                    == .untouched)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("AGENTS.md").path))
        }
        try withVault { vault, root in
            let damaged = "Text\n" + AgentWizard.startMarker + "\nbez konce\n"
            try put(damaged, root)
            #expect(
                try AgentWizard.write(in: vault, answers: sample, language: .czech, folders: folders, allowAppend: true)
                    == .untouched)
            #expect(try text(root) == damaged)
        }
    }

    @Test func duplicateMarkersAreDamagedAndNothingIsDeleted() throws {
        try withVault { vault, root in
            let one = AgentWizard.block(answers: sample, language: .czech)
            let text = one + "\n\nRuční text mezi bloky\n\n" + one + "\n"
            try put(text, root)
            #expect(AgentWizard.replacingBlock(in: text, answers: sample, language: .czech) == nil)
            #expect(
                try AgentWizard.write(in: vault, answers: sample, language: .czech, folders: folders, allowAppend: true)
                    == .untouched)
            #expect(try self.text(root) == text)
        }
    }

    @Test func theFileOfExcludedFoldersGetsTheRulesBeforeTheBlock() throws {
        try withVault { vault, root in
            let excluded = ExcludedFoldersBlock.updated("", folders: ["Archiv"]) ?? ""
            try put(excluded, root)
            let outcome = try AgentWizard.write(
                in: vault, answers: sample, language: .english, folders: folders, allowAppend: false)
            #expect(outcome == .created)
            let result = try text(root)
            #expect(result.hasPrefix(AgentWizard.startMarker))
            #expect(result.hasSuffix(excluded))
        }
    }

    @Test func currentAnswersReadFromTheFile() throws {
        try withVault { vault, root in
            #expect(AgentWizard.currentAnswers(in: vault).hasFile == false)
            try put("cizí\n", root)
            let foreign = AgentWizard.currentAnswers(in: vault)
            #expect(foreign.hasFile && foreign.answers == nil)
            try put(AgentWizard.block(answers: sample, language: .czech), root)
            #expect(AgentWizard.currentAnswers(in: vault).answers == sample)
        }
    }
}
