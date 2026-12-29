import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// `settings.json` is dataless once `evicted`.
private final class SettingsCloud: CloudFileSource, @unchecked Sendable {
    private let lock = NSLock()
    private var evicted = false
    func evict() { lock.withLock { evicted = true } }
    func isDataless(path: String, flags: UInt32) -> Bool {
        path.hasSuffix("/settings.json") && lock.withLock { evicted }
    }
    func requestDownload(of url: URL) {}
}

@Suite struct TemplatesFolderReadTests {
    /// On a case-sensitive volume `templates/` beside `Templates/` is an ordinary folder.
    @Test func theFilterDoesNotFoldTheLetterCase() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault.open(at: root)
        let index = try VaultIndex.open(vault: vault, directory: root.appendingPathComponent("index"))
        let isTemplate = index.tasksLeftOutFilter()
        #expect(isTemplate("Templates/a.md"))
        #expect(!isTemplate("templates/a.md"))
    }

    @Test func anEvictedSettingsFileIsNotReadAndTheFolderSeenLastStays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("templates-\(UUID().uuidString)")
        let metadata = root.appendingPathComponent(".note62")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"templatesFolder": "Forms"}"#.utf8).write(to: metadata.appendingPathComponent("settings.json"))
        let cloud = SettingsCloud()
        let source = ArchiveRoleSource(try Vault.open(at: root, cloud: cloud))
        cloud.evict()
        try Data(#"{"templatesFolder": "Other"}"#.utf8).write(to: metadata.appendingPathComponent("settings.json"))
        #expect(source.templatesFolder()?.path == "Forms")
    }
}
