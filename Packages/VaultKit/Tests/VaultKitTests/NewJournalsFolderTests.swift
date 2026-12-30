import Foundation
import Testing

@testable import VaultKit

/// The folder of new journals (#1547): a role with a key and a default of its own.
@Suite struct NewJournalsFolderTests {
    private func roles(_ folder: TempFolder) throws -> [String: String]? {
        let json = try JSONSerialization.jsonObject(with: try folder.read(".note62/vault.json")) as? [String: Any]
        return json?["folderRoles"] as? [String: String]
    }

    @Test func theChoiceHasAKeyOfItsOwnBesideTheDailyNotes() throws {
        try withVault { vault, folder in
            #expect(vault.newJournalsFolder == "Journals")
            try folder.mkdir("Days")
            try folder.mkdir("Books")
            try vault.setFolderRole(.journal, to: "Days")
            try vault.setNewJournalsFolder("Books")
            #expect(try roles(folder) == ["journal": "Days", "newJournals": "Books"])
            #expect(try Vault.open(at: folder.url).newJournalsFolder == "Books")
            #expect(vault.resolvingFolderRoles(VaultSettings()).dailyFolder == "Days")
            #expect(throws: VaultError.alreadyExists("Days")) { try vault.setNewJournalsFolder("Days") }
            // The default is not written and need not exist.
            try vault.setNewJournalsFolder("Journals")
            #expect(try roles(folder) == ["journal": "Days"])
        }
    }

    @Test func theChoiceAndTheDefaultFollowARenameAndAMove() throws {
        try withVault { vault, folder in
            try folder.mkdir("Journals")
            try folder.mkdir("Life")
            try vault.move(from: "Journals", to: "Diaries")
            #expect(vault.newJournalsFolder == "Diaries")
            try vault.move(from: "Diaries", to: "Life/Diaries")
            try vault.move(from: "Life", to: "Home")
            #expect(vault.newJournalsFolder == "Home/Diaries")
            #expect(try roles(folder) == ["newJournals": "Home/Diaries"])
            // In the trash the role ends like the others.
            try vault.moveToTrash("Home/Diaries")
            #expect(vault.newJournalsFolder == "Journals")
        }
    }

    @Test func onlyTheMoveOfTheDefaultFolderItselfGivesTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Journals/Trip")
            try folder.mkdir("Books")
            try vault.move(from: "Journals/Trip", to: "Trip")
            try vault.move(from: "Books", to: "Papers")
            #expect(vault.folderRoles.isEmpty)
            try vault.setFolderRole(.archive, to: "Journals")
            try vault.move(from: "Journals", to: "Old")
            #expect(try roles(folder) == ["archive": "Old"], "it is the archive")
            #expect(vault.newJournalsFolder == "Journals")
        }
    }

    @Test func theTemplateMakesNoFolderForThem() throws {
        try withVault { vault, folder in
            try vault.applyParaTemplate(names: .english)
            #expect(!folder.exists("Journals"))
            #expect(vault.folderRoles[.newJournals] == nil)
        }
    }

    @Test func theTemplateLeavesTheChosenFolderAlone() throws {
        try withVault { vault, folder in
            for name in ["Projects", "Daily Notes"] {
                try folder.mkdir(name)
                try vault.setNewJournalsFolder(name)
                try vault.applyParaTemplate(names: .english)
                #expect(vault.newJournalsFolder == name)
                #expect(vault.folderRoles.role(of: name) == .newJournals)
                #expect(vault.folderRoles[.areas] == "Areas", "the other roles are given")
                try vault.setFolderRole(.journal, to: nil)
            }
        }
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aMoveOfTheDefaultThatCannotBeWrittenIsWrittenLater() throws {
        try withVault { vault, folder in
            try folder.mkdir("Journals")
            try folder.mkdir("Books")
            let metadata = folder.url.appendingPathComponent(".note62").path
            #expect(chmod(metadata, 0o500) == 0)
            defer { chmod(metadata, 0o700) }
            try vault.move(from: "Journals", to: "Diaries")
            #expect(vault.newJournalsFolder == "Diaries")
            // Reading the file again does not bring the default back.
            vault.refreshFolderRoles(replayingMoves: false)
            #expect(vault.newJournalsFolder == "Diaries")
            chmod(metadata, 0o700)
            try vault.setFolderRole(.resources, to: "Books")
            #expect(try roles(folder) == ["newJournals": "Diaries", "resources": "Books"])
        }
    }
}
