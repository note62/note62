import Foundation
import Testing

@testable import VaultKit

/// The settings of the templates follow a rename and a move of the folder like the roles do (#1541).
@Suite struct TemplatesFolderMoveTests {
    private func makeVault(settings: String? = nil, notes: [String]) throws -> Vault {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let vault = try Vault.open(at: folder)
        for path in notes { _ = try vault.writeNote("# Text\n", to: path) }
        if let settings { try Data(settings.utf8).write(to: file(vault)) }
        return vault
    }

    private func file(_ vault: Vault) -> URL { vault.rootURL.appendingPathComponent(".note62/settings.json") }

    private func values(_ vault: Vault) -> [String?] {
        let settings = VaultSettings.load(from: vault)
        return [settings.templatesFolder, settings.dailyTemplate]
    }

    @Test func theDefaultFolderThatIsNotWrittenIsFollowed() throws {
        let vault = try makeVault(notes: ["Templates/Person.md"])
        try vault.move(from: "Templates", to: "Šablony")
        #expect(values(vault) == ["Šablony", nil])
        // Back at the default the key is not needed.
        try vault.move(from: "Šablony", to: "Templates")
        #expect(values(vault) == ["Templates", nil])
        #expect(try !String(contentsOf: file(vault), encoding: .utf8).contains("templatesFolder"))
    }

    @Test func aMoveOfAFolderAboveIsFollowedAndTheOtherKeysStay() throws {
        let vault = try makeVault(
            settings: """
                {"templatesFolder": "Areas/Forms", "dailyTemplate": "Areas/Forms/Day/Daily.md",
                 "dailyFormat": "YYYY", "ignore": ["build/"], "future": 1}
                """, notes: ["Areas/Forms/Day/Daily.md"])
        try vault.move(from: "Areas", to: "Work/Areas")
        #expect(values(vault) == ["Work/Areas/Forms", "Work/Areas/Forms/Day/Daily.md"])
        try vault.move(from: "Work/Areas/Forms", to: "Forms")
        #expect(values(vault) == ["Forms", "Forms/Day/Daily.md"])
        // A folder inside the templates: only what names a template in it changes.
        try vault.move(from: "Forms/Day", to: "Forms/Days")
        #expect(values(vault) == ["Forms", "Forms/Days/Daily.md"])
        #expect(VaultSettings.load(from: vault).dailyFormat == "YYYY")
        let text = try String(contentsOf: file(vault), encoding: .utf8)
        #expect(text.contains("build/") && text.contains("future"))
    }

    @Test func aTemplateNamedWithoutAFolderStays() throws {
        let vault = try makeVault(
            settings: #"{"dailyTemplate": "Daily"}"#, notes: ["Templates/Daily.md", "Daily/2026-12-30.md"])
        // A folder that happens to have the name of the template.
        try vault.move(from: "Daily", to: "Diary")
        #expect(values(vault) == ["Templates", "Daily"])
        try vault.move(from: "Templates", to: "Forms")
        #expect(values(vault) == ["Forms", "Daily"])
    }

    @Test func otherMovesWriteNothing() throws {
        let vault = try makeVault(notes: ["Templates/Person.md", "Templates of Mine/A.md", "Work/B.md"])
        try vault.move(from: "Templates of Mine", to: "Mine")
        try vault.move(from: "Work", to: "Works")
        try vault.move(from: "Templates/Person.md", to: "Mine/Person.md")
        #expect(!FileManager.default.fileExists(atPath: file(vault).path))
    }

    @Test func theTrashKeepsTheSettingSoTheFolderIsBackWithItsRestore() throws {
        let vault = try makeVault(settings: #"{"templatesFolder": "Forms"}"#, notes: ["Forms/A.md"])
        let trashed = try vault.moveToTrash("Forms")
        #expect(values(vault) == ["Forms", nil])
        try vault.restoreFromTrash(trashed, to: "Forms")
        #expect(values(vault) == ["Forms", nil])
    }

    @Test func aMoveIntoAHiddenFolderKeepsTheSetting() throws {
        let vault = try makeVault(settings: #"{"templatesFolder": "Forms"}"#, notes: ["Forms/A.md"])
        try vault.move(from: "Forms", to: ".old/Forms")
        #expect(values(vault) == ["Forms", nil])
    }

    @Test func aDamagedFileIsNotOverwrittenAndTheFolderMoves() throws {
        let vault = try makeVault(notes: ["Templates/A.md"])
        try Data("not json".utf8).write(to: file(vault))
        try vault.move(from: "Templates", to: "Forms")
        #expect(try vault.readNote(at: "Forms/A.md") == "# Text\n")
        #expect(try String(contentsOf: file(vault), encoding: .utf8) == "not json")
    }

    /// The usual Mac volume ignores letter case, so `templates` in the settings is the folder `Templates`.
    @Test(
        .enabled(
            if: FileManager.default.fileExists(atPath: FileManager.default.temporaryDirectory.path.uppercased())))
    func aSettingInAnotherLetterCaseIsFollowed() throws {
        let vault = try makeVault(
            settings: #"{"templatesFolder": "templates", "dailyTemplate": "templates/daily.md"}"#,
            notes: ["Templates/Daily.md"])
        try vault.move(from: "Templates", to: "Forms")
        #expect(values(vault) == ["Forms", "Forms/Daily.md"])
    }
}
