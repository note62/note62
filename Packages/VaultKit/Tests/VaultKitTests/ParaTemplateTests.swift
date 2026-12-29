import Foundation
import Testing

@testable import VaultKit

@Suite struct ParaTemplateTests {

    @Test func templateCreatesFoldersWithRolesInBothLanguages() throws {
        let cases: [(ParaFolderNames, [String])] = [
            (.english, ["Inbox", "Projects", "Areas", "Resources", "Archive", "Daily Notes"]),
            (.czech, ["Inbox", "Projekty", "Oblasti", "Zdroje", "Archiv", "Denní poznámky"]),
        ]
        for (names, expected) in cases {
            try withVault { vault, folder in
                let roles = try vault.applyParaTemplate(names: names)
                #expect(FolderRole.allCases.compactMap { roles[$0] } == expected)
                for name in expected { #expect(folder.exists(name)) }
                #expect(try Vault.open(at: folder.url).folderRoles == roles)
            }
        }
    }

    @Test func templateUsesExistingFoldersWithoutTouchingTheirContent() throws {
        try withVault { vault, folder in
            try folder.write("Projects/p/note.md", "keep\n")
            try vault.applyParaTemplate(names: .english)
            let kept = try folder.read("Projects/p/note.md")
            #expect(String(bytes: kept, encoding: .utf8) == "keep\n")
            #expect(vault.subfolderNames(of: .projects) == ["p"])
        }
    }

    @Test func templateTwiceChangesNothing() throws {
        try withVault { vault, _ in
            let first = try vault.applyParaTemplate(names: .czech)
            #expect(try vault.applyParaTemplate(names: .czech) == first)
        }
    }

    @Test func templateRefusesBadNamesAndCreatesNothing() throws {
        try withVault { vault, folder in
            try folder.write("Areas", "a file\n")
            #expect(throws: VaultError.self) { try vault.applyParaTemplate(names: .english) }  // a file in the way
            #expect(!folder.exists("Inbox"))
            var clash = ParaFolderNames.english
            clash.archive = "inbox"
            #expect(throws: VaultError.self) { try vault.applyParaTemplate(names: clash) }
            var nested = ParaFolderNames.english
            nested.archive = "A/B"
            #expect(throws: VaultError.self) { try vault.applyParaTemplate(names: nested) }
            var hidden = ParaFolderNames.english
            hidden.archive = ".trash"
            #expect(throws: VaultError.self) { try vault.applyParaTemplate(names: hidden) }
            var empty = ParaFolderNames.english
            empty.archive = "  "
            #expect(throws: VaultError.self) { try vault.applyParaTemplate(names: empty) }
            #expect(!folder.exists("Inbox") && !folder.exists("Archive"))
            #expect(vault.folderRoles.isEmpty)
        }
    }

    @Test func templateTakesFoldersFromOtherRoles() throws {
        try withVault { vault, folder in
            try folder.mkdir("Projects")
            try vault.setFolderRole(.areas, to: "Projects")  // the user had mixed them up
            let roles = try vault.applyParaTemplate(names: .english)
            #expect(roles[.projects] == "Projects")
            #expect(roles[.areas] == "Areas")
        }
    }

    @Test func templateNeverTakesTheFolderOfTheJournal() throws {
        try withVault { vault, folder in
            try folder.mkdir("Projects")
            try vault.setFolderRole(.journal, to: "Projects")  // allowed in Settings
            let roles = try vault.applyParaTemplate(names: .english)
            #expect(roles[.journal] == "Projects")
            #expect(roles[.projects] == nil)
            #expect(roles[.areas] == "Areas")
            #expect(try Vault.open(at: folder.url).folderRoles[.journal] == "Projects")
        }
    }

    @Test func templateKeepsTheSpellingOfAnExistingFolderOnACaseInsensitiveVolume() throws {
        try withVault { vault, folder in
            try folder.mkdir("areas")
            let roles = try vault.applyParaTemplate(names: .english)
            // On a case-sensitive volume "Areas" is a second folder; on a case-insensitive one it is "areas".
            let listing = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            let caseInsensitive = !listing.contains("Areas")
            #expect(roles[.areas] == (caseInsensitive ? "areas" : "Areas"))
            #expect(vault.folder(for: .areas) != nil)
        }
    }
}
