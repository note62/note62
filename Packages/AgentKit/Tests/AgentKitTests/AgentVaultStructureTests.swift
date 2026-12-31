import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("Vault structure block of AGENTS.md")
struct AgentVaultStructureTests {
    private let full = AgentVaultStructure.Layout(
        inbox: "Inbox", projects: "Projects", areas: "Areas", resources: "Resources", archive: "Archive",
        journal: "Journal", templates: "Templates")
    private let answers = AgentWizardAnswers()
    private let folders = AgentInstructionsFile.Folders(daily: nil, templates: "Templates", inbox: nil)

    private func withVault<T>(_ body: (Vault, URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("agents-structure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(Vault.open(at: root), root)
    }

    private func text(_ root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent("AGENTS.md"), encoding: .utf8)
    }

    private func put(_ text: String, _ root: URL) throws {
        try text.write(to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
    }

    // MARK: Content

    @Test func fullParaHasAllFoldersTasksProjectAndReview() {
        let block = AgentVaultStructure.block(layout: full, language: .english)
        #expect(block.hasPrefix(AgentVaultStructure.startMarker) && block.hasSuffix(AgentVaultStructure.endMarker))
        for expected in [
            "## Vault structure (Note62)", "| `Inbox/` | Inbox |", "| `Projects/` | Projects |", "| `Areas/` | Areas |",
            "| `Resources/` | Resources |", "| `Archive/` | Archive |", "| `Journal/` | Daily notes |",
            "| `Templates/` | Templates |", "### Where to put a new task", "1. the note the task belongs to",
            "2. the note of the project (`Projects/`) or the index note of the area (`Areas/`)",
            "3. the inbox (`Inbox/`)", "section \u{201C}Tasks\u{201D}", "### Projects", "`Projects/Project name.md`",
            "`type: project`, `status: active`, `area: <area>`", "Move a finished or abandoned project to `Archive/`",
            "### Review", "`Inbox/`; projects in progress", "tasks past their due date", "Delete or move nothing",
        ] {
            #expect(block.contains(expected), "\(expected)")
        }
    }

    @Test func fullParaInCzech() {
        let block = AgentVaultStructure.block(layout: full, language: .czech)
        for expected in [
            "## Struktura vaultu (Note62)", "| Složka | Role |", "| `Areas/` | Oblasti |",
            "| Projekty |", "| Zdroje |", "| Archiv |", "| Denní poznámky |", "| Šablony |", "### Kam zapsat nový úkol",
            "poznámka, ke které úkol patří", "sekce „Tasks“", "### Projekt", "`area: <oblast>`", "až po mém potvrzení",
            "### Revize", "úkoly po termínu", "Nic přitom nemaž ani nepřesouvej",
        ] {
            #expect(block.contains(expected), "\(expected)")
        }
        #expect(!block.contains("Where to put"))
    }

    @Test func aPartialLayoutLeavesOutTheUnusedRoles() {
        let layout = AgentVaultStructure.Layout(inbox: "Prijate", resources: "Zdroje 2", templates: "Sablony")
        let block = AgentVaultStructure.block(layout: layout, language: .english)
        #expect(block.contains("| `Prijate/` | Inbox |") && block.contains("| `Zdroje 2/` | Resources |"))
        #expect(block.contains("| `Sablony/` | Templates |"))
        for absent in ["Projects", "Areas", "Archive", "Journal", "### Projects", "project (", "area ("] {
            #expect(!block.contains(absent), "\(absent)")
        }
        // Without projects and areas a task goes into the note or the inbox only.
        #expect(block.contains("2. the inbox (`Prijate/`)"))
        #expect(!block.contains("status: active"))
        #expect(block.contains("`Prijate/`"))
    }

    @Test func aPipeInAFolderNameDoesNotBreakTheTable() {
        let block = AgentVaultStructure.block(layout: .init(inbox: "A|B"), language: .english)
        #expect(block.contains("| `A\\|B/` | Inbox |"))
    }

    @Test func noRolesMeansNoBlock() {
        #expect(!AgentVaultStructure.Layout(templates: "Templates").hasRoles)
        #expect(full.hasRoles)
    }

    /// The usual Mac volume ignores letter case, so the default `Templates` is the folder `templates`.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: NSTemporaryDirectory().uppercased())))
    func theFolderOfTemplatesIsNamedAsTheVaultSpellsIt() throws {
        try withVault { vault, root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("templates"), withIntermediateDirectories: false)
            #expect(AgentVaultStructure.Layout(vault: vault).templates == "templates")
        }
    }

    // MARK: Merging

    @Test func replacingKeepsTheTextBeforeAndAfterTheBlock() throws {
        let old = AgentVaultStructure.block(layout: .init(inbox: "Inbox"), language: .english)
        let before = "# My rules\r\n\r\nBe kind. <b>\u{00E9}</b>\r\n\r\n"
        let after = "\r\n\r\n## Mine\r\nstays exactly\r\n"
        let source = before + old.replacingOccurrences(of: "\n", with: "\r\n") + after
        let result = try #require(
            AgentVaultStructure.replacingBlock(in: source, layout: full, language: .english))
        #expect(result.hasPrefix(before) && result.hasSuffix(after))
        #expect(result.contains("| `Projects/` | Projects |"))
        #expect(!result.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    @Test func replacingWithNoRolesRemovesTheBlockAndKeepsTheRest() throws {
        let block = AgentVaultStructure.block(layout: full, language: .english)
        let source = "Before\n\n" + block + "\n\nAfter\n"
        let result = AgentVaultStructure.replacingBlock(in: source, layout: .init(), language: .english)
        #expect(result == "Before\n\n\nAfter\n")
    }

    @Test func damagedMarkersAreNotTouched() {
        let source = "x\n" + AgentVaultStructure.startMarker + "\nno end\n"
        #expect(AgentVaultStructure.replacingBlock(in: source, layout: full, language: .english) == nil)
        if case .damaged = AgentVaultStructure.markerRange(in: source) {} else { Issue.record("expected damaged") }
    }

    /// The folders, the keys of the frontmatter and the tool are the same in every language.
    @Test(arguments: [TextLanguage.german, .spanish, .french])
    func aPreparedLanguageHasItsOwnTexts(language: TextLanguage) {
        let block = AgentVaultStructure.block(layout: full, language: language)
        let english = AgentVaultStructure.block(layout: full, language: .english)
        let lines = block.components(separatedBy: "\n")
        let englishLines = english.components(separatedBy: "\n")
        #expect(lines.count == englishLines.count)
        for (line, original) in zip(lines, englishLines) where original.contains(" ") && !original.hasPrefix("<!--") {
            #expect(line != original)
        }
        for kept in ["`status: active`", "`status: done`", "`add_task`"] { #expect(block.contains(kept)) }
    }

    @Test func theLanguageOfAnExistingBlockIsRecognised() {
        #expect(AgentVaultStructure.language(in: AgentVaultStructure.block(layout: full, language: .czech)) == .czech)
        #expect(
            AgentVaultStructure.language(in: AgentVaultStructure.block(layout: full, language: .english)) == .english)
        #expect(AgentVaultStructure.language(in: "nothing") == nil)
    }

    // MARK: The wizard

    @Test func aNewFileHasTheWizardBlockTheStructureAndTheTemplate() throws {
        try withVault { vault, root in
            try vault.applyParaTemplate(names: .english)
            let layout = AgentVaultStructure.Layout(vault: vault)
            #expect(layout.hasRoles && layout.projects == "Projects")
            let outcome = try AgentWizard.write(
                in: vault, answers: answers, language: .english, folders: folders, structure: layout,
                allowAppend: false)
            #expect(outcome == .created)
            let written = try text(root)
            let wizard = try #require(written.range(of: AgentWizard.startMarker))
            let structure = try #require(written.range(of: AgentVaultStructure.startMarker))
            let template = try #require(written.range(of: "# Rules for agents in this vault"))
            #expect(wizard.lowerBound < structure.lowerBound && structure.lowerBound < template.lowerBound)
        }
    }

    @Test func aVaultWithoutRolesGetsNoStructureBlock() throws {
        try withVault { vault, root in
            let layout = AgentVaultStructure.Layout(vault: vault)
            #expect(!layout.hasRoles)
            try AgentWizard.write(
                in: vault, answers: answers, language: .english, folders: folders, structure: layout,
                allowAppend: false)
            #expect(!(try text(root)).contains(AgentVaultStructure.startMarker))
        }
    }

    @Test func anExistingFileWithTextOfItsOwnAsksFirstThenKeepsItsText() throws {
        try withVault { vault, root in
            try vault.applyParaTemplate(names: .czech)
            let mine = "# Moje pravidla\n\nNic neměnit.\n"
            try put(mine, root)
            let layout = AgentVaultStructure.Layout(vault: vault)
            let first = try AgentWizard.write(
                in: vault, answers: answers, language: .czech, folders: folders, structure: layout,
                allowAppend: false)
            #expect(first == .needsConfirmation)
            #expect(try text(root) == mine)
            let second = try AgentWizard.write(
                in: vault, answers: answers, language: .czech, folders: folders, structure: layout,
                allowAppend: true)
            #expect(second == .updated)
            let written = try text(root)
            #expect(written.hasPrefix(mine))
            #expect(written.contains("## Struktura vaultu (Note62)") && written.contains("| `Projekty/` | Projekty |"))
        }
    }

    @Test func rewritingTheWizardRefreshesTheStructureWithoutAskingAgain() throws {
        try withVault { vault, root in
            try vault.applyParaTemplate(names: .english)
            let layout = AgentVaultStructure.Layout(vault: vault)
            try put("Before\n", root)
            try AgentWizard.write(
                in: vault, answers: answers, language: .english, folders: folders, structure: layout,
                allowAppend: true)
            let reduced = AgentVaultStructure.Layout(inbox: "Inbox", templates: "Templates")
            let outcome = try AgentWizard.write(
                in: vault, answers: answers, language: .english, folders: folders, structure: reduced,
                allowAppend: false)
            #expect(outcome == .updated)
            let written = try text(root)
            #expect(written.hasPrefix("Before\n") && !written.contains("| `Projects/` |"))
            #expect(written.contains("| `Inbox/` | Inbox |"))
        }
    }

    // MARK: Refreshing

    @Test func statusAndRefreshFollowTheRolesAndKeepTheOwnersText() throws {
        try withVault { vault, root in
            #expect(AgentVaultStructure.status(in: vault) == .absent)
            try vault.applyParaTemplate(names: .english)
            let layout = AgentVaultStructure.Layout(vault: vault)
            let before = "Start of mine.\n\n"
            let after = "\n\nEnd of mine.\n"
            try put(before + AgentVaultStructure.block(layout: layout, language: .english) + after, root)
            #expect(AgentVaultStructure.status(in: vault) == .current)

            try vault.setFolderRole(.archive, to: nil)
            #expect(AgentVaultStructure.status(in: vault) == .outdated)
            #expect(try AgentVaultStructure.refresh(in: vault))
            let refreshed = try text(root)
            #expect(refreshed.hasPrefix(before) && refreshed.hasSuffix(after))
            #expect(!refreshed.contains("| `Archive/` |"))
            #expect(AgentVaultStructure.status(in: vault) == .current)
            #expect(try !AgentVaultStructure.refresh(in: vault))
        }
    }

    @Test func refreshKeepsTheLanguageOfTheBlockAndIgnoresAFileWithoutOne() throws {
        try withVault { vault, root in
            try put("Only mine.\n", root)
            #expect(AgentVaultStructure.status(in: vault) == .absent)
            try vault.applyParaTemplate(names: .czech)
            try put(
                AgentVaultStructure.block(layout: .init(inbox: "Starý"), language: .czech) + "\n", root)
            #expect(try AgentVaultStructure.refresh(in: vault))
            let written = try text(root)
            #expect(written.contains("## Struktura vaultu (Note62)") && written.contains("| `Projekty/` |"))
        }
    }

    @Test func aLockedFileIsNotOffered() throws {
        try withVault { vault, root in
            try vault.applyParaTemplate(names: .english)
            try put("N62LOCK payload", root)
            #expect(AgentVaultStructure.status(in: vault) == .absent)
        }
    }
}
