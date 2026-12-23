import Foundation
import IndexKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The files with these names are dataless until ``finish()``; downloads are only counted.
private final class DownloadingCloud: CloudFileSource, @unchecked Sendable {
    private let lock = NSLock()
    private var evicted: Set<String>
    private var requests = 0
    var requested: Bool { lock.withLock { requests > 0 } }

    init(_ names: String...) { evicted = Set(names) }

    func evict(_ name: String) { lock.withLock { _ = evicted.insert(name) } }

    func finish() { lock.withLock { evicted = [] } }

    func isDataless(path: String, flags: UInt32) -> Bool {
        lock.withLock { evicted.contains(URL(fileURLWithPath: path).lastPathComponent) }
    }

    func requestDownload(of url: URL) { lock.withLock { requests += 1 } }
}

/// What waits for a download is picked up in the same session once the file is here (#1131).
@MainActor
@Suite struct NotDownloadedNoteTests {
    private func session(
        _ folder: TempFolder, _ cloud: DownloadingCloud, extractor: CountingExtractor? = nil
    ) throws -> VaultSession {
        let index = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(
            vault: try Vault.open(at: folder.url, cloud: cloud), watcherBackend: .polling(interval: 0.1),
            indexLocation: .directory(index), dayNotifications: NotificationCenter())
        if let extractor {
            session.enrichmentJob.services = EnrichmentServices(
                makeEmbedder: { nil }, makeExtractor: { extractor }, warmup: AttachmentModelWarmup())
        }
        return session
    }

    @Test(.timeLimit(.minutes(1)))
    func aNoteSaysItIsBeingDownloadedThenOpensAndIsFound() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nkolibrik\n")
        let cloud = DownloadingCloud("A.md")
        let session = try session(folder, cloud)
        await session.start()
        defer { session.stop() }
        await session.waitForIndex()
        let index = try #require(session.index)
        #expect(try await index.note(atPath: "A.md") == nil)

        session.open("A.md")

        #expect(await eventually { session.note == .failed(path: "A.md", .notDownloaded) })
        #expect(session.openNote == nil)
        #expect(await eventually { cloud.requested })
        cloud.finish()
        #expect(await eventually { session.openNote?.text.contains("kolibrik") == true })
        var indexed = false
        for _ in 0..<200 where !indexed {
            indexed = try await index.note(atPath: "A.md") != nil
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(indexed)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAttachmentIsReadOnceItIsDownloaded() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\n![[scan.png]]\n")
        try folder.writeBytes("scan.png", [1, 2, 3])
        let cloud = DownloadingCloud()
        let extractor = CountingExtractor(text: "kolibrik")
        let session = try session(folder, cloud, extractor: extractor)
        await session.start()
        defer { session.stop() }
        await session.waitForIndex()
        // Indexed, its text not read yet, when the system removes the local content.
        cloud.evict("scan.png")
        session.setReadsAttachments(true)
        #expect(await eventually { !session.isEnriching })
        #expect(extractor.readCount == 0)
        // The watcher looks every 0.1 s: it has to see the file without content before it sees it arrive.
        try await Task.sleep(for: .seconds(1))

        cloud.finish()

        #expect(await eventually { extractor.readCount == 1 })
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeOnTheServerArrivesOnceTheFileIsDownloaded() async throws {
        let rig = try await Rig()
        let cloud = DownloadingCloud()
        let service = SyncService(vault: try Vault.open(at: rig.folder.url, cloud: cloud), services: rig.services)
        service.start()
        defer { service.stop() }
        #expect(await eventually { service.lastCompletedRun > 0 })
        let evicted = DownloadingCloud("A.md")
        service.stop()
        let second = SyncService(vault: try Vault.open(at: rig.folder.url, cloud: evicted), services: rig.services)
        _ = await rig.backend.server.put("A.md", "# A\nfrom the server\n")
        second.start()
        defer { second.stop() }
        #expect(await eventually { second.lastCompletedRun > 0 })
        #expect(evicted.requested)
        #expect(try rig.folder.readText("A.md") == "# A\n")

        evicted.finish()
        second.vaultDidChange([.changed("A.md")])

        #expect(await eventually { (try? rig.folder.readText("A.md")) == "# A\nfrom the server\n" })
    }

    @Test(.timeLimit(.minutes(1)))
    func aSnippetIsSynchronizedOnceItIsDownloaded() async throws {
        let rig = try await Rig()
        try rig.folder.write(".note62/snippets/.wide.css.icloud", "")
        let service = SyncService(
            vault: try Vault.open(at: rig.folder.url, cloud: DownloadingCloud()), services: rig.services)
        service.start()
        defer { service.stop() }
        #expect(await eventually { service.failure != nil })

        try rig.folder.remove(".note62/snippets/.wide.css.icloud")
        try rig.folder.write(".note62/snippets/wide.css", "body {}\n")

        // Nothing reports a change in `.note62/`: the retry takes it.
        #expect(await eventually { service.failure == nil && service.lastCompletedRun > 0 })
        #expect(await rig.backend.server.paths().contains(".note62/snippets/wide.css"))
    }
}
