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
        #expect(source.templatesFolder() == "Forms")
    }
}
