import Foundation
import Testing

@testable import VaultKit

/// A vault that could not read its ignore rules must not show what they may leave out (#1321).
@Suite struct IgnoreRulesReadTests {
    private func makeVault(settings: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ignore-\(UUID().uuidString)")
        for folder in [".note62", "Private"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("secret".utf8).write(to: root.appendingPathComponent("Private/a.md"))
        _ = try Vault.open(at: root)
        try Data(settings.utf8).write(to: root.appendingPathComponent(".note62/settings.json"))
        return root
    }

    /// `true` when the vault opens and counts the note of the ignored folder as content.
    private func shows(_ root: URL) -> Bool {
        guard let vault = try? Vault.open(at: root) else { return false }
        return !vault.isExcluded("Private/a.md", isDirectory: false)
    }

    private struct EvictedSettings: CloudFileSource {
        func isDataless(path: String, flags: UInt32) -> Bool { path.hasSuffix("/settings.json") }
        func requestDownload(of url: URL) {}
    }

    @Test func theReaderTellsTheCasesApart() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"]}"#)
        let url = root.appendingPathComponent(".note62/settings.json")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: root)
        }
        let vault = try Vault.open(at: root)
        func read() -> VaultSettingsFile { VaultSettings.readFile(of: vault) }

        #expect(read() == .read(VaultSettings(), ignore: ["Private/"]))
        #expect(VaultSettings.readFile(of: try Vault.open(at: root, cloud: EvictedSettings())) == .notDownloaded)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(read() == .unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        for damaged in [#"{"ignore": ["Private/"],"#, "[]", #"{"ignore": "Private/"}"#] {
            try Data(damaged.utf8).write(to: url)
            #expect(read() == .damaged(VaultSettings()), "\(damaged)")
        }
        try Data(#"{"templatesFolder": "Forms", "ignore": 1}"#.utf8).write(to: url)
        #expect(read() == .damaged(VaultSettings(templatesFolder: "Forms")))
        try FileManager.default.removeItem(at: url)
        #expect(read() == .missing)
    }

    @Test func readableRulesHideTheFolder() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"]}"#)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!shows(root))
    }

    @Test func anUnreadableFileIsNotAnEmptyList() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"]}"#)
        let settings = root.appendingPathComponent(".note62/settings.json").path
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: settings)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: settings)
        #expect(!shows(root))
    }

    @Test func aDamagedFileIsNotAnEmptyList() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"],"#)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!shows(root))
    }
}
