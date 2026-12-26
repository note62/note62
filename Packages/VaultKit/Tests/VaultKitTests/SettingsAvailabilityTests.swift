import Foundation
import Testing

@testable import VaultKit

/// `settings.json` is not downloaded.
private final class EvictedSettings: CloudFileSource, @unchecked Sendable {
    func isDataless(path: String, flags: UInt32) -> Bool { path.hasSuffix("/settings.json") }
    func requestDownload(of url: URL) {}
}

@Suite struct SettingsAvailabilityTests {
    @Test func anEvictedSettingsFileIsNotTheDefaults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)")
        let metadata = root.appendingPathComponent(".note62")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"templatesFolder": "Forms"}"#.utf8).write(to: metadata.appendingPathComponent("settings.json"))
        #expect(VaultSettings.loadIfAvailable(from: try Vault.open(at: root))?.templatesFolder == "Forms")
        let evicted = try Vault.open(at: root, ignore: IgnoreRules(patterns: []), cloud: EvictedSettings())
        #expect(VaultSettings.loadIfAvailable(from: evicted) == nil)
    }

    @Test func aSettingsFileThatOnlyHasAPlaceholderIsNotWrittenOver() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)")
        let metadata = root.appendingPathComponent(".note62")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault.open(at: root)
        // Evicted while the vault is open: only a placeholder stands where the file was.
        try Data().write(to: metadata.appendingPathComponent(CloudPlaceholder.name(for: "settings.json")))
        #expect(throws: VaultError.self) {
            try VaultSettings.saveTemplates(folder: "Forms", dailyTemplate: nil, to: vault)
        }
        #expect(!FileManager.default.fileExists(atPath: metadata.appendingPathComponent("settings.json").path))
    }
}
