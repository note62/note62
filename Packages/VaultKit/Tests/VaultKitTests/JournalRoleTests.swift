import Foundation
import Testing

@testable import VaultKit

/// The role Journal (docs/01): the folder of the daily notes, "Don't use" and the migration of `dailyFolder`.
@Suite struct JournalRoleTests {
    private func manifestJSON(_ folder: TempFolder) throws -> [String: Any] {
        let data = try folder.read(".note62/vault.json")
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func theRoleDecidesTheDailyFolder() throws {
        try withVault { vault, folder in
            try folder.mkdir("Denik")
            let plain = VaultSettings()
            #expect(vault.resolvingFolderRoles(plain).dailyFolder == "Journal")
            try vault.setFolderRole(.journal, to: "Denik")
            let resolved = vault.resolvingFolderRoles(plain)
            #expect(resolved.dailyFolder == "Denik")
            #expect(DailyNote.path(for: sample, settings: resolved).hasPrefix("Denik/"))
            // The setting of the file stays the fallback for older versions.
            #expect(plain.dailyFolder == "Journal")
        }
    }

    @Test func theRoleFollowsARenamedFolder() throws {
        try withVault { vault, folder in
            try folder.mkdir("Denik")
            try vault.setFolderRole(.journal, to: "Denik")
            try vault.move(from: "Denik", to: "Journal 2")
            #expect(vault.folderRoles[.journal] == "Journal 2")
            #expect(vault.resolvingFolderRoles(VaultSettings()).dailyFolder == "Journal 2")
        }
    }

    @Test func dontUseIsKeptApartFromNoRole() throws {
        try withVault { vault, folder in
            #expect(!vault.folderRoles.isUnused(.journal))
            try vault.setFolderRole(.journal, unused: true)
            #expect(vault.folderRoles.isUnused(.journal))
            #expect(vault.folderRoles[.journal] == nil)
            #expect(try manifestJSON(folder)["unusedRoles"] as? [String] == ["journal"])
            #expect(try Vault.open(at: folder.url).folderRoles.isUnused(.journal))
            // The fallback folder stays for the files that exist.
            #expect(vault.resolvingFolderRoles(VaultSettings()).dailyFolder == "Journal")

            try vault.setFolderRole(.journal, unused: false)
            #expect(!vault.folderRoles.isUnused(.journal))
            #expect(try manifestJSON(folder)["unusedRoles"] == nil)
        }
    }

    @Test func aFolderAndDontUseExcludeEachOther() throws {
        try withVault { vault, folder in
            try folder.mkdir("Denik")
            try vault.setFolderRole(.journal, unused: true)
            try vault.setFolderRole(.journal, to: "Denik")
            #expect(!vault.folderRoles.isUnused(.journal))
            #expect(vault.folderRoles[.journal] == "Denik")
            try vault.setFolderRole(.journal, unused: true)
            #expect(vault.folderRoles[.journal] == nil)
            // The template does not override "Don't use".
            try vault.applyParaTemplate(names: .english)
            #expect(vault.folderRoles.isUnused(.journal))
            #expect(vault.folderRoles[.journal] == nil)
            #expect(!folder.exists("Daily Notes"))
        }
    }

    @Test func theTemplateAdoptsTheExistingDailyFolder() throws {
        try withVault { vault, folder in
            // The default folder with notes in it, the template names the journal in another language.
            try folder.write("Journal/2026-01-01.md")
            try vault.applyParaTemplate(names: .czech)
            #expect(vault.folderRoles[.journal] == "Journal")
            #expect(!folder.exists("Denní poznámky"))
        }
        try withVault { vault, folder in
            // A daily folder of its own wins over the default one.
            try folder.write("Diary/2026-01-01.md")
            try folder.mkdir("Journal")
            try Data(#"{"dailyFolder":"Diary"}"#.utf8).write(
                to: folder.url.appendingPathComponent(".note62/settings.json"))
            try vault.applyParaTemplate(names: .czech)
            #expect(vault.folderRoles[.journal] == "Diary")
            #expect(!folder.exists("Denní poznámky"))
        }
    }

    @Test func aWriteOfTheRolesKeepsUnknownKeysOfTheManifest() throws {
        try withVault { vault, folder in
            let url = folder.url.appendingPathComponent(".note62/vault.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object["futureKey"] = ["a": 1]
            try JSONSerialization.data(withJSONObject: object).write(to: url)
            try folder.mkdir("Diary")
            try vault.setFolderRole(.journal, to: "Diary")
            let written = try manifestJSON(folder)
            #expect((written["futureKey"] as? [String: Int]) == ["a": 1])
            #expect((written["folderRoles"] as? [String: String]) == ["journal": "Diary"])
        }
    }

    @Test func refreshingTheRolesReadsAChangeFromOutside() throws {
        try withVault { vault, folder in
            try folder.mkdir("Diary")
            let url = folder.url.appendingPathComponent(".note62/vault.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object["folderRoles"] = ["journal": "Diary"]
            try JSONSerialization.data(withJSONObject: object).write(to: url)
            #expect(vault.folderRoles[.journal] == nil)
            vault.refreshFolderRoles()
            #expect(vault.folderRoles[.journal] == "Diary")
        }
    }

    @Test func unusedRolesOfANewerVersionSurviveAWrite() throws {
        try withVault { vault, folder in
            let url = folder.url.appendingPathComponent(".note62/vault.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object["unusedRoles"] = ["someFutureRole"]
            try JSONSerialization.data(withJSONObject: object).write(to: url)
            vault.refreshFolderRoles()
            try folder.mkdir("Diary")
            try vault.setFolderRole(.journal, to: "Diary")
            #expect((try manifestJSON(folder)["unusedRoles"] as? [String]) == ["someFutureRole"])
            try vault.setFolderRole(.inbox, unused: true)
            #expect((try manifestJSON(folder)["unusedRoles"] as? [String]) == ["inbox", "someFutureRole"])
        }
    }

    @Test func vaultsOpenedOnTheSameFolderShareTheRoles() throws {
        try withVault { vault, folder in
            try folder.mkdir("Old")
            let other = try Vault.open(at: folder.url)
            try vault.setFolderRole(.archive, to: "Old")
            #expect(other.folderRoles[.archive] == "Old")
            try other.setFolderRole(.archive, to: nil)
            #expect(vault.folderRoles[.archive] == nil)
        }
    }

    @Test func aMoveThatCameInDuringAWriteStaysPending() {
        var roles = FolderRoles()
        try? roles.set(.journal, to: "Old")
        let store = FolderRoleStore(roles)
        store.followWithoutWriting(from: "Other", to: "Else")
        // A write replays the one pending move...
        let replayed = store.pending.count
        // ...and while it runs another folder (the journal) moves without the lock.
        store.followWithoutWriting(from: "Old", to: "New")
        store.commit(roles, replayed: replayed)
        #expect(store.pending.count == 1)
        #expect(store.value[.journal] == "New")
    }

    @Test func theTemplateKeepsTheFolderOfTheJournal() throws {
        try withVault { vault, folder in
            try folder.mkdir("Diary")
            try vault.setFolderRole(.journal, to: "Diary")
            try vault.applyParaTemplate(names: .english)
            #expect(vault.folderRoles[.journal] == "Diary")
            #expect(!folder.exists("Daily Notes"))
        }
    }

    @Test func aVaultWithItsOwnDailyFolderGetsTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Diary")
            let settings = VaultSettings(json: Data(#"{"dailyFolder":"Diary"}"#.utf8))
            #expect(settings.dailyFolderWasSet)
            vault.adoptJournalRole(from: settings)
            #expect(vault.folderRoles[.journal] == "Diary")
        }
    }

    @Test func theMigrationLeavesOtherCasesAlone() throws {
        try withVault { vault, folder in
            let own = VaultSettings(json: Data(#"{"dailyFolder":"Diary"}"#.utf8))
            // The folder does not exist.
            vault.adoptJournalRole(from: own)
            #expect(vault.folderRoles[.journal] == nil)
            // No daily folder of its own: the default stays a fallback, no role is written.
            try folder.mkdir("Journal")
            vault.adoptJournalRole(from: VaultSettings())
            #expect(vault.folderRoles[.journal] == nil)
            // "Don't use" is respected.
            try folder.mkdir("Diary")
            try vault.setFolderRole(.journal, unused: true)
            vault.adoptJournalRole(from: own)
            #expect(vault.folderRoles[.journal] == nil)
            // A folder that has another role is not taken.
            try vault.setFolderRole(.journal, unused: false)
            try vault.setFolderRole(.inbox, to: "Diary")
            vault.adoptJournalRole(from: own)
            #expect(vault.folderRoles[.journal] == nil)
        }
    }

    @Test func theTemplateCreatesTheJournalFolder() throws {
        try withVault { vault, folder in
            try vault.applyParaTemplate(names: .czech)
            #expect(folder.exists("Denní poznámky"))
            #expect(vault.folderRoles[.journal] == "Denní poznámky")
        }
    }
}

/// 2026-12-11 08:05:09 UTC
private let sample = Date(timeIntervalSince1970: 1_796_976_309)
