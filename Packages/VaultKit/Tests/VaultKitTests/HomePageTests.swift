import Foundation
import Testing

@testable import VaultKit

@Suite struct HomePageTests {
    private func makeVault() throws -> Vault {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Vault.open(at: folder)
    }

    @Test func defaultsToNone() throws {
        let vault = try makeVault()
        #expect(vault.loadHomePage() == .none)
    }

    @Test func storesNoteAndDailyAndNone() throws {
        let vault = try makeVault()
        try vault.setHomePage(.note("Hub/Start.md"))
        #expect(vault.loadHomePage() == .note("Hub/Start.md"))
        try vault.setHomePage(.dailyNote)
        #expect(vault.loadHomePage() == .dailyNote)
        try vault.setHomePage(.none)
        #expect(vault.loadHomePage() == .none)
        // A reopened vault reads it from the file.
        try vault.setHomePage(.note("A.md"))
        #expect(try Vault.open(at: vault.rootURL).loadHomePage() == .note("A.md"))
    }

    @Test func unusableValuesAreNone() {
        #expect(HomePage(stored: ["kind": "note", "path": "../x.md"]) == .none)
        #expect(HomePage(stored: ["kind": "note", "path": ".note62/x.md"]) == .none)
        #expect(HomePage(stored: ["kind": "note"]) == .none)
        #expect(HomePage(stored: ["kind": "other"]) == .none)
        #expect(HomePage(stored: nil) == .none)
    }

    @Test func followsRenameMoveAndFolderMove() throws {
        let vault = try makeVault()
        try vault.setHomePage(.note("Hub/Start.md"))
        try vault.followHomePage([(from: "Hub/Start.md", to: "Hub/Home.md")])
        #expect(vault.loadHomePage() == .note("Hub/Home.md"))
        try vault.followHomePage([(from: "Hub", to: "Areas/Hub")])
        #expect(vault.loadHomePage() == .note("Areas/Hub/Home.md"))
        try vault.followHomePage([(from: "Other.md", to: "Else.md")])
        #expect(vault.loadHomePage() == .note("Areas/Hub/Home.md"))
    }

    /// A move that no window makes (an agent through the server) is followed too: the vault moves it.
    @Test func aMoveOfTheVaultIsFollowed() throws {
        let vault = try makeVault()
        _ = try vault.writeNote("# Start\n", to: "Hub/Start.md")
        try vault.setHomePage(.note("Hub/Start.md"))
        try vault.move(from: "Hub/Start.md", to: "Hub/Home.md")
        #expect(vault.loadHomePage() == .note("Hub/Home.md"))
        try vault.move(from: "Hub", to: "Areas/Hub")
        #expect(vault.loadHomePage() == .note("Areas/Hub/Home.md"))
    }

    @Test func keepsRolesAndUnknownKeys() throws {
        let vault = try makeVault()
        try FileManager.default.createDirectory(
            at: vault.rootURL.appendingPathComponent("Journal"), withIntermediateDirectories: true)
        try vault.setFolderRole(.journal, to: "Journal")
        try vault.setHomePage(.dailyNote)
        #expect(vault.loadHomePage() == .dailyNote)
        vault.refreshFolderRoles()
        #expect(vault.folderRoles[.journal] == "Journal")
        // Changing a role does not lose the home page.
        try vault.setFolderRole(.inbox, to: nil)
        try FileManager.default.createDirectory(
            at: vault.rootURL.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        try vault.setFolderRole(.inbox, to: "Inbox")
        #expect(vault.loadHomePage() == .dailyNote)
    }
}
