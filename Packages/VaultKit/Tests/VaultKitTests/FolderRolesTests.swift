import Foundation
import Testing

@testable import VaultKit

@Suite struct FolderRolesTests {
    private func manifestJSON(_ folder: TempFolder) throws -> [String: Any] {
        let data = try folder.read(".note62/vault.json")
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Compatibility

    @Test func vaultWithoutRolesHasNoneAndFileIsUntouched() throws {
        try withVault { vault, folder in
            #expect(vault.folderRoles.isEmpty)
            #expect(vault.folder(for: .areas) == nil)
            let json = try manifestJSON(folder)
            #expect(json["folderRoles"] == nil)
        }
    }

    @Test func oldManifestWithoutRolesStillOpensAndGetsRolesOnFirstChange() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let id = UUID()
        try folder.write(
            ".note62/vault.json", "{\"vaultID\":\"\(id.uuidString)\",\"formatVersion\":1,\"name\":\"Old\"}\n")
        try folder.mkdir("Areas")
        let vault = try Vault.open(at: folder.url)
        #expect(vault.folderRoles.isEmpty)
        try vault.setFolderRole(.areas, to: "Areas")
        let reopened = try Vault.open(at: folder.url)
        #expect(reopened.id == id)
        #expect(reopened.name == "Old")
        #expect(reopened.folderRoles[.areas] == "Areas")
    }

    @Test func rolesAreReadAndWrittenAsAJsonObject() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try folder.mkdir("Projects")
            try vault.setFolderRole(.areas, to: "Areas")
            try vault.setFolderRole(.projects, to: "Projects")
            let roles = try #require(try manifestJSON(folder)["folderRoles"] as? [String: String])
            #expect(roles == ["areas": "Areas", "projects": "Projects"])
            #expect(vault.folder(for: .areas) == "Areas")
        }
    }

    @Test func unknownRolesAndKeysSurviveARewrite() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let id = UUID()
        try folder.write(
            ".note62/vault.json",
            "{\"vaultID\":\"\(id.uuidString)\",\"formatVersion\":1,\"name\":\"V\",\"folderRoles\":{\"someday\":\"Later\"}}"
        )
        try folder.mkdir("Inbox")
        let vault = try Vault.open(at: folder.url)
        try vault.setFolderRole(.inbox, to: "Inbox")
        let roles = try #require(try manifestJSON(folder)["folderRoles"] as? [String: String])
        #expect(roles == ["someday": "Later", "inbox": "Inbox"])
    }

    @Test func unusableStoredValuesAreDroppedAndDuplicatesKeepTheFirstRole() {
        let roles = FolderRoles(stored: [
            "areas": "../outside", "projects": "/abs", "inbox": ".note62", "resources": "Same", "archive": "same",
        ])
        #expect(roles[.areas] == nil && roles[.projects] == nil && roles[.inbox] == nil)
        #expect(roles[.resources] == "Same")
        // "same" differs in letter case: it is another folder name, so both roles are kept.
        #expect(roles[.archive] == "same")
        let duplicate = FolderRoles(stored: ["projects": "X", "areas": "X"])
        #expect(duplicate[.projects] == "X" && duplicate[.areas] == nil)  // projects comes before areas
    }

    // MARK: Setting

    @Test func settingRejectsMissingFileRootHiddenAndSharedFolders() throws {
        try withVault { vault, folder in
            try folder.write("note.md")
            try folder.mkdir("A")
            try folder.mkdir(".hidden")
            #expect(throws: VaultError.notFound("Nope")) { try vault.setFolderRole(.areas, to: "Nope") }
            #expect(throws: VaultError.invalidPath("note.md")) { try vault.setFolderRole(.areas, to: "note.md") }
            #expect(throws: VaultError.self) { try vault.setFolderRole(.areas, to: "") }
            #expect(throws: VaultError.self) { try vault.setFolderRole(.areas, to: ".hidden") }
            #expect(throws: VaultError.self) { try vault.setFolderRole(.areas, to: ".note62") }
            #expect(throws: VaultError.self) { try vault.setFolderRole(.areas, to: "../x") }
            try vault.setFolderRole(.areas, to: "A")
            #expect(throws: VaultError.alreadyExists("A")) { try vault.setFolderRole(.projects, to: "A") }
            try vault.setFolderRole(.areas, to: "A")  // again for the same role is fine
            #expect(vault.folderRoles.role(of: "A") == .areas)
        }
    }

    @Test func settingNilTakesTheRoleAway() throws {
        try withVault { vault, folder in
            try folder.mkdir("A")
            try vault.setFolderRole(.areas, to: "A")
            try vault.setFolderRole(.areas, to: nil)
            #expect(vault.folderRoles.isEmpty)
            let json = try manifestJSON(folder)
            #expect(json["folderRoles"] == nil)
        }
    }

    @Test func nestedRoleFolderIsAllowed() throws {
        try withVault { vault, folder in
            try folder.mkdir("Para/Areas/Health")
            try vault.setFolderRole(.areas, to: "Para/Areas")
            #expect(vault.subfolderNames(of: .areas) == ["Health"])
        }
    }

    @Test func subfolderNamesSkipFilesHiddenAndMissingFolder() throws {
        try withVault { vault, folder in
            #expect(vault.subfolderNames(of: .areas).isEmpty)
            try folder.mkdir("Areas/Work")
            try folder.mkdir("Areas/Health")
            try folder.mkdir("Areas/.git")
            try folder.write("Areas/readme.md")
            try vault.setFolderRole(.areas, to: "Areas")
            #expect(vault.subfolderNames(of: .areas) == ["Health", "Work"])
            try FileManager.default.removeItem(atPath: folder.path("Areas"))
            #expect(vault.folder(for: .areas) == nil)  // configured, but the folder is gone
            #expect(vault.folderRoles[.areas] == "Areas")
            #expect(vault.subfolderNames(of: .areas).isEmpty)
        }
    }

    // MARK: Following moves

    @Test func renamingTheRoleFolderMovesTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas/Work")
            try vault.setFolderRole(.areas, to: "Areas")
            try vault.move(from: "Areas", to: "Oblasti")
            #expect(vault.folderRoles[.areas] == "Oblasti")
            #expect(try Vault.open(at: folder.url).folderRoles[.areas] == "Oblasti")
            #expect(vault.folder(for: .areas) == "Oblasti")
        }
    }

    @Test func movingTheParentOrTheRoleFolderIntoAnotherFolderKeepsTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Para/Areas")
            try folder.mkdir("Projects")
            try vault.setFolderRole(.areas, to: "Para/Areas")
            try vault.setFolderRole(.projects, to: "Projects")
            try vault.move(from: "Para", to: "Archive/Para")
            #expect(vault.folderRoles[.areas] == "Archive/Para/Areas")
            #expect(vault.folderRoles[.projects] == "Projects")
            try vault.move(from: "Projects", to: "Archive/Projects")
            #expect(vault.folderRoles[.projects] == "Archive/Projects")
        }
    }

    @Test func movingASiblingWithTheSamePrefixDoesNotTouchTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try folder.mkdir("Areas2")
            try vault.setFolderRole(.areas, to: "Areas")
            try vault.move(from: "Areas2", to: "Other")
            #expect(vault.folderRoles[.areas] == "Areas")
        }
    }

    @Test func movingANoteLeavesRolesAlone() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try folder.write("a.md")
            try vault.setFolderRole(.areas, to: "Areas")
            try vault.move(from: "a.md", to: "Areas/a.md")
            #expect(vault.folderRoles[.areas] == "Areas")
        }
    }

    @Test func renameChangingOnlyLetterCaseFollowsToo() throws {
        try withVault { vault, folder in
            try folder.mkdir("areas")
            try vault.setFolderRole(.areas, to: "areas")
            try vault.move(from: "areas", to: "Areas")
            #expect(vault.folderRoles[.areas] == "Areas")
        }
    }

    @Test func trashingTheRoleFolderOrItsParentDropsTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Para/Areas")
            try folder.mkdir("Inbox")
            try vault.setFolderRole(.areas, to: "Para/Areas")
            try vault.setFolderRole(.inbox, to: "Inbox")
            try vault.moveToTrash("Para")
            #expect(vault.folderRoles[.areas] == nil)
            #expect(vault.folderRoles[.inbox] == "Inbox")
            #expect(try Vault.open(at: folder.url).folderRoles[.areas] == nil)
        }
    }

    @Test func failedMoveKeepsTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try folder.mkdir("Taken")
            try vault.setFolderRole(.areas, to: "Areas")
            #expect(throws: VaultError.alreadyExists("Taken")) { try vault.move(from: "Areas", to: "Taken") }
            #expect(vault.folderRoles[.areas] == "Areas")
        }
    }

    @Test func rolesAreSharedByCopiesOfTheVault() throws {
        try withVault { vault, folder in
            try folder.mkdir("A")
            let copy = vault
            try vault.setFolderRole(.inbox, to: "A")
            #expect(copy.folderRoles[.inbox] == "A")
        }
    }

    @Test func changeMadeByAnotherCopyIsKeptWhenSettingAnotherRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("A")
            try folder.mkdir("B")
            try folder.mkdir("C")
            try vault.setFolderRole(.inbox, to: "A")
            // Another opener (another process, or a synced file) sets a second role.
            let other = try Vault.open(at: folder.url)
            try other.setFolderRole(.archive, to: "B")
            try vault.setFolderRole(.areas, to: "C")
            #expect(vault.folderRoles[.archive] == "B")  // read back from the file, not lost
            #expect(try Vault.open(at: folder.url).folderRoles.assigned.count == 3)
        }
    }

    @Test func moveFollowsARoleAssignedByAnotherOpenerSinceThisOneOpened() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            let other = try Vault.open(at: folder.url)
            try other.setFolderRole(.areas, to: "Areas")
            #expect(vault.folderRoles.isEmpty)  // this value has not seen it
            try vault.move(from: "Areas", to: "Oblasti")
            #expect(try Vault.open(at: folder.url).folderRoles[.areas] == "Oblasti")
            #expect(vault.folderRoles[.areas] == "Oblasti")
        }
    }

    @Test func trashFollowsARoleAssignedByAnotherOpener() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try Vault.open(at: folder.url).setFolderRole(.areas, to: "Areas")
            try vault.moveToTrash("Areas")
            #expect(try Vault.open(at: folder.url).folderRoles[.areas] == nil)
        }
    }

    @Test func moveThatCouldNotBeWrittenIsReplayedByTheNextWrite() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try folder.mkdir("Other")
            try vault.setFolderRole(.areas, to: "Areas")
            let metadata = folder.path(".note62")
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: metadata)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: metadata) }
            guard (try? Data().write(to: URL(fileURLWithPath: metadata + "/probe"))) == nil else {
                try? FileManager.default.removeItem(atPath: metadata + "/probe")
                return  // running with privileges that ignore the permissions: nothing to simulate
            }
            try vault.move(from: "Areas", to: "Oblasti")  // the move works, writing vault.json does not
            #expect(vault.folderRoles[.areas] == "Oblasti")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: metadata)
            try vault.setFolderRole(.inbox, to: "Other")
            let roles = try Vault.open(at: folder.url).folderRoles
            #expect(roles[.areas] == "Oblasti")
            #expect(roles[.inbox] == "Other")
        }
    }

    @Test func folderNamesWithSurroundingSpacesKeepTheirSpelling() throws {
        try withVault { vault, folder in
            try folder.mkdir(" Work ")
            try vault.setFolderRole(.projects, to: " Work ")
            #expect(vault.folderRoles[.projects] == " Work ")
            #expect(vault.folder(for: .projects) == " Work ")
            try folder.mkdir("Work")
            #expect(vault.folder(for: .projects) == " Work ")
        }
    }

    @Test func movingToADestinationWithATrailingSlashKeepsRolePathsClean() throws {
        try withVault { vault, folder in
            try folder.mkdir("Para/Areas")
            try vault.setFolderRole(.areas, to: "Para/Areas")
            try vault.move(from: "Para", to: "Renamed/")
            #expect(vault.folderRoles[.areas] == "Renamed/Areas")
            #expect(vault.folder(for: .areas) == "Renamed/Areas")
        }
    }

    @Test func folderOfAnUnknownRoleCannotBeGivenToAKnownRole() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(
            ".note62/vault.json",
            "{\"vaultID\":\"\(UUID().uuidString)\",\"formatVersion\":1,\"name\":\"V\",\"folderRoles\":{\"someday\":\"Later\"}}"
        )
        try folder.mkdir("Later")
        let vault = try Vault.open(at: folder.url)
        #expect(throws: VaultError.alreadyExists("Later")) { try vault.setFolderRole(.inbox, to: "Later") }
        #expect(vault.folderRoles[.inbox] == nil)
        // A known role wins over an unknown one in a file that already has both.
        let both = FolderRoles(stored: ["someday": "X", "inbox": "X"])
        #expect(both[.inbox] == "X")
    }

    @Test func movingARoleFolderIntoAHiddenFolderEndsTheRoleEverywhere() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try vault.setFolderRole(.areas, to: "Areas")
            try vault.move(from: "Areas", to: ".hidden/Areas")
            #expect(vault.folderRoles[.areas] == nil)
            #expect(try Vault.open(at: folder.url).folderRoles[.areas] == nil)
        }
    }

    @Test func descendantSpellingIsKeptWhenAParentMoves() throws {
        try withVault { vault, folder in
            let decomposed = "Cafe\u{301}"
            try folder.mkdir("Para/\(decomposed)")
            try vault.setFolderRole(.areas, to: "Para/\(decomposed)")
            try vault.move(from: "Para", to: "Renamed")
            let role = try #require(vault.folderRoles[.areas])
            #expect(Array(role.unicodeScalars) == Array("Renamed/\(decomposed)".unicodeScalars))
            #expect(vault.folder(for: .areas) != nil)
        }
    }

    @Test func staleRoleOnTheDestinationGivesWayToTheMovedFolder() throws {
        try withVault { vault, folder in
            try folder.mkdir("A")
            try folder.mkdir("B")
            try vault.setFolderRole(.areas, to: "A")
            try vault.setFolderRole(.projects, to: "B")
            try FileManager.default.removeItem(atPath: folder.path("B"))  // removed outside the app
            try vault.move(from: "A", to: "B")
            #expect(vault.folderRoles[.areas] == "B")
            #expect(vault.folderRoles[.projects] == nil)
            let reopened = try Vault.open(at: folder.url).folderRoles
            #expect(reopened[.areas] == "B")
        }
    }

    @Test func successiveMovesOfOneFolderLeaveTheRoleOnTheLastName() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try vault.setFolderRole(.areas, to: "Areas")
            for index in 1...8 {
                let from = index == 1 ? "Areas" : "Areas\(index - 1)"
                try vault.move(from: from, to: "Areas\(index)")
            }
            #expect(vault.folderRoles[.areas] == "Areas8")
            #expect(vault.folder(for: .areas) == "Areas8")
            #expect(try Vault.open(at: folder.url).folderRoles[.areas] == "Areas8")
        }
    }

    @Test func moveStillWorksWhenTheRolesCannotBeLocked() throws {
        try withVault { vault, folder in
            try folder.mkdir("Plain")
            let metadata = folder.path(".note62")
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: metadata)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: metadata) }
            try vault.move(from: "Plain", to: "Renamed")
            #expect(folder.exists("Renamed"))
        }
    }

    @Test func assignmentToAFolderThatWentAwayIsRefusedAfterTheMove() throws {
        try withVault { vault, folder in
            try folder.mkdir("A")
            try vault.move(from: "A", to: "B")
            #expect(throws: VaultError.notFound("A")) { try vault.setFolderRole(.areas, to: "A") }
            #expect(vault.folderRoles.isEmpty)
        }
    }

    // MARK: PARA template

    @Test func templateCreatesFoldersWithRolesInBothLanguages() throws {
        let cases: [(ParaFolderNames, [String])] = [
            (.english, ["Inbox", "Projects", "Areas", "Resources", "Archive"]),
            (.czech, ["Inbox", "Projekty", "Oblasti", "Zdroje", "Archiv"]),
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
}
