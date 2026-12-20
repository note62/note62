import Foundation
import Testing

@testable import VaultKit

/// The record of the files the app wrote into a new vault (#976): local state in `.note62/`, never synchronized.
@Suite struct StarterFilesTests {
    @Test func aVaultHasNoStarterFilesAtFirst() throws {
        try withVault { vault, _ in
            #expect(vault.starterFiles().isEmpty)
        }
    }

    @Test func recordsKeepPathAndHash() throws {
        try withVault { vault, _ in
            vault.recordStarterFile(path: "Welcome.md", sha256: "aa")
            vault.recordStarterFile(path: "AGENTS.md", sha256: "bb")
            #expect(
                vault.starterFiles() == [
                    StarterFile(path: "Welcome.md", sha256: "aa"), StarterFile(path: "AGENTS.md", sha256: "bb"),
                ])
        }
    }

    @Test func aRecordOfTheSamePathIsReplaced() throws {
        try withVault { vault, _ in
            vault.recordStarterFile(path: "Welcome.md", sha256: "aa")
            vault.recordStarterFile(path: "Welcome.md", sha256: "cc")
            #expect(vault.starterFiles() == [StarterFile(path: "Welcome.md", sha256: "cc")])
        }
    }

    @Test func forgettingDropsEverything() throws {
        try withVault { vault, folder in
            vault.recordStarterFile(path: "Welcome.md", sha256: "aa")
            vault.forgetStarterFiles()
            #expect(vault.starterFiles().isEmpty)
            #expect(!folder.exists(".note62/starter-files.json"))
        }
    }

    @Test func theRecordSurvivesReopeningTheVault() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try Vault.open(at: folder.url).recordStarterFile(path: "Welcome.md", sha256: "aa")
        #expect(try Vault.open(at: folder.url).starterFiles() == [StarterFile(path: "Welcome.md", sha256: "aa")])
    }

    @Test func aDamagedRecordIsNoRecord() throws {
        try withVault { vault, folder in
            try Data("not json".utf8).write(to: folder.url.appendingPathComponent(".note62/starter-files.json"))
            #expect(vault.starterFiles().isEmpty)
            // It can be written over.
            vault.recordStarterFile(path: "Welcome.md", sha256: "aa")
            #expect(vault.starterFiles().count == 1)
        }
    }

    @Test func theRecordIsNotPartOfTheVault() throws {
        try withVault { vault, _ in
            vault.recordStarterFile(path: "Welcome.md", sha256: "aa")
            #expect(vault.isExcluded(".note62/starter-files.json", isDirectory: false))
        }
    }
}
