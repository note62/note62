import Foundation
import Testing

@testable import VaultKit

@Suite struct QuickNoteTests {
    private func makeVault() throws -> Vault {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("quick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Vault.open(at: folder)
    }

    @Test func hasNoNoteUntilOneIsChosen() throws {
        let vault = try makeVault()
        #expect(vault.loadQuickNote() == nil)
        try vault.setQuickNote("Inbox/Scratchpad.md")
        #expect(vault.loadQuickNote() == "Inbox/Scratchpad.md")
        // A reopened vault reads it from the file.
        #expect(try Vault.open(at: vault.rootURL).loadQuickNote() == "Inbox/Scratchpad.md")
        try vault.setQuickNote(nil)
        #expect(vault.loadQuickNote() == nil)
    }

    @Test func unusablePathsAreRefused() throws {
        let vault = try makeVault()
        #expect(throws: VaultError.self) { try vault.setQuickNote("../x.md") }
        #expect(throws: VaultError.self) { try vault.setQuickNote(".note62/x.md") }
        #expect(throws: VaultError.self) { try vault.setQuickNote("/abs.md") }
        #expect(vault.loadQuickNote() == nil)
    }

    @Test func adoptingNeverOverwritesAChoice() throws {
        let vault = try makeVault()
        #expect(try vault.adoptQuickNote("Inbox/Zápisník.md") == "Inbox/Zápisník.md")
        // Another device with another language adopts its own name afterwards: the first one stays.
        #expect(try vault.adoptQuickNote("Inbox/Scratchpad.md") == "Inbox/Zápisník.md")
        #expect(vault.loadQuickNote() == "Inbox/Zápisník.md")
    }

    @Test func followsRenameAndMoveOfTheNoteAndOfItsFolder() throws {
        let vault = try makeVault()
        _ = try vault.writeNote("a\n", to: "Inbox/Dřív.md")
        try vault.setQuickNote("Inbox/Dřív.md")
        try vault.move(from: "Inbox/Dřív.md", to: "Inbox/Zápisník.md")
        #expect(vault.loadQuickNote() == "Inbox/Zápisník.md")
        try vault.move(from: "Inbox", to: "Areas/Inbox")
        #expect(vault.loadQuickNote() == "Areas/Inbox/Zápisník.md")
        _ = try vault.writeNote("b\n", to: "Other.md")
        try vault.move(from: "Other.md", to: "Else.md")
        #expect(vault.loadQuickNote() == "Areas/Inbox/Zápisník.md")
    }

    @Test func aLockedNoteIsFollowedByItsLogicalPath() {
        let move = [(from: "Inbox/Dřív.md.n62lock", to: "Areas/Zápisník.md.n62lock")]
        #expect(QuickNote.following("Inbox/Dřív.md", move) == "Areas/Zápisník.md")
        // Locking and unlocking is the same note under another name: nothing moves.
        let lock = [(from: "Inbox/Dřív.md", to: "Inbox/Dřív.md.n62lock")]
        #expect(QuickNote.following("Inbox/Dřív.md", lock) == "Inbox/Dřív.md")
        let unlock = [(from: "Inbox/Dřív.md.n62lock", to: "Inbox/Dřív.md")]
        #expect(QuickNote.following("Inbox/Dřív.md", unlock) == "Inbox/Dřív.md")
    }

    @Test func aLockedNoteIsStoredByItsLogicalPath() throws {
        let vault = try makeVault()
        try vault.setQuickNote("Ideas.md.n62lock")
        #expect(vault.loadQuickNote() == "Ideas.md")
    }

    @Test func noRoleIsMadeWhenTheVaultIsOpenedEvenWithAnOldCaptureNote() throws {
        let vault = try makeVault()
        _ = try vault.writeNote("old\n", to: "Inbox/Capture.md")
        let reopened = try Vault.open(at: vault.rootURL)
        #expect(reopened.loadQuickNote() == nil)
        // The note stays an ordinary note, and the vault file is not touched.
        #expect(try Vault.open(at: vault.rootURL).loadQuickNote() == nil)
        #expect(try reopened.readNote(at: "Inbox/Capture.md") == "old\n")
    }

    @Test func aNoteInTheTrashStaysNamed() throws {
        let vault = try makeVault()
        _ = try vault.writeNote("a\n", to: "Inbox/Zápisník.md")
        try vault.setQuickNote("Inbox/Zápisník.md")
        try vault.moveToTrash("Inbox/Zápisník.md")
        #expect(vault.loadQuickNote() == "Inbox/Zápisník.md")
    }

    @Test func writingKeepsTheRolesAndUnknownKeys() throws {
        let vault = try makeVault()
        try vault.setFolderRole(.inbox, to: nil)
        let url = vault.rootURL.appendingPathComponent(".note62/vault.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["futureKey"] = "kept"
        object["folderRoles"] = ["areas": "Areas"]
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        try vault.setQuickNote("Inbox/Zápisník.md")
        let after = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(after["futureKey"] as? String == "kept")
        #expect((after["folderRoles"] as? [String: String])?["areas"] == "Areas")
        #expect(after["quickNote"] as? String == "Inbox/Zápisník.md")
    }
}
