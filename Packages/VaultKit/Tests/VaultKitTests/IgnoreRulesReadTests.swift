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

    private final class EvictedSettings: CloudFileSource, @unchecked Sendable {
        private(set) var requested: [String] = []
        func isDataless(path: String, flags: UInt32) -> Bool { path.hasSuffix("/settings.json") }
        func requestDownload(of url: URL) { requested.append(url.lastPathComponent) }
    }

    /// What opening the vault throws, `nil` when it opens.
    private func refusal(_ root: URL, cloud: any CloudFileSource = SystemCloudFileSource()) -> VaultError? {
        do {
            _ = try Vault.open(at: root, cloud: cloud)
            return nil
        } catch {
            return error as? VaultError
        }
    }

    @Test(.enabled(if: getuid() != 0, "root ignores file permissions"))
    func theReaderTellsTheCasesApart() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"]}"#)
        let url = root.appendingPathComponent(".note62/settings.json")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: root)
        }
        let vault = try Vault.open(at: root)
        func read() -> VaultSettingsFile { VaultSettings.readFile(of: vault) }

        #expect(read() == .read(VaultSettings(), ignore: ["Private/"]))
        let evicted = try Vault.open(at: root, ignore: IgnoreRules(patterns: []), cloud: EvictedSettings())
        #expect(VaultSettings.readFile(of: evicted) == .notDownloaded)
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

    @Test(.enabled(if: getuid() != 0, "root ignores file permissions"))
    func anUnreadableFileIsNotAnEmptyList() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"]}"#)
        let settings = root.appendingPathComponent(".note62/settings.json").path
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: settings)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: settings)
        #expect(!shows(root))
        #expect(refusal(root)?.settingsRefusal?.hasPrefix(".note62/settings.json cannot be read") == true)
        // Readable again: the next opening takes the rules over.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: settings)
        #expect(refusal(root) == nil)
        #expect(!shows(root))
    }

    @Test func aDamagedFileIsNotAnEmptyList() throws {
        let damaged = #"{"ignore": ["Private/"],"#
        let root = try makeVault(settings: damaged)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!shows(root))
        #expect(refusal(root) == .damagedSettings(".note62/settings.json"))
        // Never repaired or written over.
        let url = root.appendingPathComponent(".note62/settings.json")
        #expect(try String(contentsOf: url, encoding: .utf8) == damaged)
    }

    @Test func anEvictedFileIsAskedForAndTheVaultDoesNotOpen() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"]}"#)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = EvictedSettings()
        #expect(refusal(root, cloud: cloud) == .notDownloaded("settings.json"))
        #expect(cloud.requested == ["settings.json"])
    }

    @Test func aMissingFileAndAFileWithoutTheKeyMeanNoRules() throws {
        let root = try makeVault(settings: #"{"templatesFolder": "Forms"}"#)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(shows(root))
        try FileManager.default.removeItem(at: root.appendingPathComponent(".note62/settings.json"))
        #expect(shows(root))
    }

    @Test func anOpenVaultKeepsItsRules() throws {
        let root = try makeVault(settings: #"{"ignore": ["Private/"]}"#)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault.open(at: root)
        try Data("{".utf8).write(to: root.appendingPathComponent(".note62/settings.json"))
        #expect(VaultSettings.readFile(of: vault) == .damaged(VaultSettings()))
        #expect(vault.isExcluded("Private/a.md", isDirectory: false))
    }

    @Test func theVaultIDIsReplacedWithoutReadingTheSettings() throws {
        let root = try makeVault(settings: "{")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try Vault.open(at: root, ignore: IgnoreRules(patterns: [])).id
        #expect(try Vault.replaceVaultID(at: root, from: old, to: UUID()) == .replaced)
    }
}
