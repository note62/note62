import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite("Folders named by the default AGENTS.md")
struct AgentInstructionsFoldersTests {
    private func withVault<T>(_ body: (Vault, URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("agents-folders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(Vault.open(at: root), root)
    }

    @Test func aVaultWithoutSettingsGetsTheDefaultFolders() throws {
        try withVault { vault, _ in
            let folders = AgentInstructionsFile.Folders(vault: vault)
            #expect(folders.templates == VaultSettings.defaultTemplatesFolder)
            #expect(folders.daily == VaultSettings.defaultDailyFolder)
            #expect(folders.inbox == nil)
        }
    }

    @Test func theFoldersOfTheVaultSettingsAreUsed() throws {
        try withVault { vault, root in
            let settings = root.appendingPathComponent(".note62", isDirectory: true)
            try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
            try Data(#"{"dailyFolder":"Deník","templatesFolder":"Šablony"}"#.utf8)
                .write(to: settings.appendingPathComponent("settings.json"))
            let folders = AgentInstructionsFile.Folders(vault: vault)
            #expect(folders.daily == "Deník")
            #expect(folders.templates == "Šablony")
        }
    }
}
