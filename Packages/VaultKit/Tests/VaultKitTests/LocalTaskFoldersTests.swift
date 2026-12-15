import Foundation
import Testing

@testable import VaultKit

/// The role "Tasks only in notes" (docs/07, "Lokální úkoly"): any number of folders, stored in `vault.json` and
/// shared like the other roles, following a move or a rename of the folder.
@Suite struct LocalTaskFoldersTests {
    @Test func rolesCanBeGivenToManyFoldersAndAreStoredInTheManifest() throws {
        try withVault { vault, folder in
            try folder.mkdir("Reviews")
            try folder.mkdir("Journal/Deep")
            try vault.setLocalTasks("Reviews", enabled: true)
            try vault.setLocalTasks("Journal", enabled: true)
            #expect(vault.localTaskFolders == ["Reviews", "Journal"])
            let data = try folder.read(".note62/vault.json")
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["localTaskFolders"] as? [String] == ["Reviews", "Journal"])
            #expect(json["folderRoles"] == nil)
            #expect(try Vault.open(at: folder.url).localTaskFolders == ["Reviews", "Journal"])
        }
    }

    @Test func theRoleCoversSubfoldersButIsMarkedOnTheFolderOnly() throws {
        try withVault { vault, folder in
            try folder.mkdir("Journal/Deep")
            try vault.setLocalTasks("Journal", enabled: true)
            let roles = vault.folderRoles
            #expect(roles.hasLocalTasks("Journal"))
            #expect(!roles.hasLocalTasks("Journal/Deep"))
            #expect(roles.isInLocalTaskFolder("Journal/Deep/note.md"))
            #expect(!roles.isInLocalTaskFolder("Journals/note.md"))
        }
    }

    @Test func theSameChoiceTurnsTheRoleOffAgainAndTheKeyLeavesTheFile() throws {
        try withVault { vault, folder in
            try folder.mkdir("Reviews")
            try vault.setLocalTasks("Reviews", enabled: true)
            try vault.setLocalTasks("Reviews/", enabled: true)
            let listing = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            if !listing.contains("reviews"), FileManager.default.fileExists(atPath: folder.path("reviews")) {
                // A case-insensitive volume: the alias spelling resolves to the same folder.
                try vault.setLocalTasks("reviews/", enabled: true)
            }
            #expect(vault.localTaskFolders == ["Reviews"])
            try vault.setLocalTasks("Reviews", enabled: false)
            #expect(vault.localTaskFolders.isEmpty)
            #expect(vault.folderRoles.isEmpty)
            let data = try folder.read(".note62/vault.json")
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["localTaskFolders"] == nil)
        }
    }

    @Test func missingFileRootAndHiddenFoldersAreRefused() throws {
        try withVault { vault, folder in
            try folder.write("note.md", "x")
            try folder.mkdir(".hidden")
            #expect(throws: VaultError.self) { try vault.setLocalTasks("Nowhere", enabled: true) }
            #expect(throws: VaultError.self) { try vault.setLocalTasks("note.md", enabled: true) }
            #expect(throws: VaultError.self) { try vault.setLocalTasks(".hidden", enabled: true) }
            #expect(throws: VaultError.self) { try vault.setLocalTasks("", enabled: true) }
            #expect(vault.localTaskFolders.isEmpty)
        }
    }

    @Test func aFolderThatIsGoneCanStillBeCleanedUp() throws {
        try withVault { vault, folder in
            try folder.mkdir("Reviews")
            try vault.setLocalTasks("Reviews", enabled: true)
            try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Reviews"))
            try vault.setLocalTasks("Reviews", enabled: false)
            #expect(vault.localTaskFolders.isEmpty)
        }
    }

    @Test func renamingOrMovingTheFolderOrItsParentMovesTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Para/Reviews")
            try folder.mkdir("Journal")
            try vault.setLocalTasks("Para/Reviews", enabled: true)
            try vault.setLocalTasks("Journal", enabled: true)
            try vault.move(from: "Journal", to: "Deník")
            #expect(vault.localTaskFolders == ["Para/Reviews", "Deník"])
            try vault.move(from: "Para", to: "Archive/Para")
            #expect(vault.localTaskFolders == ["Archive/Para/Reviews", "Deník"])
            #expect(try Vault.open(at: folder.url).localTaskFolders == ["Archive/Para/Reviews", "Deník"])
        }
    }

    @Test func aSiblingWithTheSamePrefixAndANoteMoveLeaveTheRoleAlone() throws {
        try withVault { vault, folder in
            try folder.mkdir("Reviews")
            try folder.mkdir("Reviews2")
            try folder.write("Reviews/a.md", "x")
            try vault.setLocalTasks("Reviews", enabled: true)
            try vault.move(from: "Reviews2", to: "Other")
            try vault.move(from: "Reviews/a.md", to: "a.md")
            #expect(vault.localTaskFolders == ["Reviews"])
        }
    }

    @Test func trashingTheFolderOrItsParentEndsTheRole() throws {
        try withVault { vault, folder in
            try folder.mkdir("Para/Reviews")
            try folder.mkdir("Journal")
            try vault.setLocalTasks("Para/Reviews", enabled: true)
            try vault.setLocalTasks("Journal", enabled: true)
            try vault.moveToTrash("Para")
            #expect(vault.localTaskFolders == ["Journal"])
            #expect(try Vault.open(at: folder.url).localTaskFolders == ["Journal"])
        }
    }

    @Test func aRoleAssignedByAnotherOpenerIsKeptByAMoveHere() throws {
        try withVault { vault, folder in
            try folder.mkdir("Journal")
            let other = try Vault.open(at: folder.url)
            try other.setLocalTasks("Journal", enabled: true)
            #expect(vault.localTaskFolders == ["Journal"])  // the openers of one folder share the roles
            try vault.move(from: "Journal", to: "Deník")
            #expect(vault.localTaskFolders == ["Deník"])
            #expect(try Vault.open(at: folder.url).localTaskFolders == ["Deník"])
        }
    }

    @Test func otherRolesAndUnknownKeysSurviveAndNeitherTouchesTheOther() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(
            ".note62/vault.json",
            "{\"vaultID\":\"\(UUID().uuidString)\",\"formatVersion\":1,\"name\":\"V\",\"future\":1}")
        try folder.mkdir("Inbox")
        try folder.mkdir("Reviews")
        let vault = try Vault.open(at: folder.url)
        try vault.setLocalTasks("Reviews", enabled: true)
        try vault.setFolderRole(.inbox, to: "Inbox")
        try vault.setFolderRole(.inbox, to: nil)
        let data = try folder.read(".note62/vault.json")
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["future"] as? Int == 1)
        #expect(json["localTaskFolders"] as? [String] == ["Reviews"])
        #expect(json["folderRoles"] == nil)
    }

    @Test func storedValuesAreCleanedAndTheFingerprintFollowsTheFolders() {
        let roles = FolderRoles(stored: nil, localTasks: ["A", "a/", "/abs", "../x", ".h", "B"])
        #expect(roles.localTaskFolders == ["A", "a", "B"])
        var changed = roles
        try? changed.setLocalTasks("B", enabled: false)
        #expect(changed.fingerprint != roles.fingerprint)
        #expect(!changed.hasSameSpelling(as: roles))
    }
}
