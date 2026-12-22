import Foundation
import Testing

@testable import VaultKit

/// Every file named `Evicted.md` is dataless; downloads are only noted.
private final class EvictedCloud: CloudFileSource, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [String] = []
    private var arrived = false
    var requested: [String] { lock.withLock { requests } }
    func arrive() { lock.withLock { arrived = true } }

    func isDataless(path: String, flags: UInt32) -> Bool {
        path.hasSuffix("/Evicted.md") && !lock.withLock { arrived }
    }
    func requestDownload(of url: URL) { lock.withLock { requests.append(url.lastPathComponent) } }
}

@Suite struct CloudFilesTests {
    private let root: URL
    private let cloud = EvictedCloud()

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cloudfiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func put(_ name: String, _ text: String = "text\n") throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != ".note62" }.sorted()
    }

    @Test func aPlaceholderName() {
        #expect(CloudPlaceholder.realName(of: ".Note.md.icloud") == "Note.md")
        #expect(CloudPlaceholder.name(for: "Note.md") == ".Note.md.icloud")
        for name in ["Note.md", "Note.icloud", ".icloud", ".hidden"] {
            #expect(CloudPlaceholder.realName(of: name) == nil)
        }
    }

    @Test func theTreeListsThemUnderTheirNamesAsNotDownloaded() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault.open(at: root, cloud: cloud)
        try put("Evicted.md")
        try put(".Placeholder.md.icloud")
        try put("Here.md")
        try put(".Here.md.icloud")

        let files = try vault.scan().files

        #expect(files.map(\.path) == ["Evicted.md", "Here.md", "Placeholder.md"])
        #expect(files.map(\.isDownloaded) == [false, true, false])
    }

    @Test(arguments: ["Evicted.md", "Placeholder.md"])
    func itIsNeitherReadNorWritten(_ path: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault.open(at: root, cloud: cloud)
        try put("Evicted.md")
        try put(".Placeholder.md.icloud")
        let before = try names()

        #expect(throws: VaultError.notDownloaded(path)) { try vault.readNote(at: path) }
        // Reading alone asks for nothing: a search or an index does not download the vault.
        #expect(cloud.requested.isEmpty)
        #expect(throws: VaultError.notDownloaded(path)) { try vault.writeNote("", to: path) }
        #expect(throws: VaultError.notDownloaded(path)) {
            try vault.writeNote("new", to: path, ifUnchangedFrom: "")
        }
        #expect(throws: VaultError.notDownloaded(path)) { try vault.replaceNote("new", at: path) }
        #expect(try names() == before)
        #expect(cloud.requested.contains(path))
    }

    @Test func thePollingWatcherReportsTheArrivalOfTheContent() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault.open(at: root, cloud: cloud)
        try put("Evicted.md")
        let watcher = vault.makeWatcher(backend: .polling(interval: 0.05))
        let stream = try watcher.startStream()
        defer { watcher.stop() }

        // Size, time and inode stay: only the availability differs.
        cloud.arrive()

        var changes: [VaultChange] = []
        for await batch in stream {
            changes = batch
            break
        }
        #expect(changes == [.changed("Evicted.md")])
    }

    @Test func aManifestThatIsNotDownloadedIsNotReplaced() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let metadata = root.appendingPathComponent(".note62", isDirectory: true)
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try put(".note62/.vault.json.icloud")

        #expect(throws: VaultError.notDownloaded("vault.json")) { try Vault.open(at: root, cloud: cloud) }
        #expect(!FileManager.default.fileExists(atPath: metadata.appendingPathComponent("vault.json").path))
        #expect(cloud.requested == ["vault.json"])
    }
}
