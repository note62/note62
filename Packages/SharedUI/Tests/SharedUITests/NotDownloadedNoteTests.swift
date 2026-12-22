import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// `A.md` is dataless until a download of it is asked for.
private final class DownloadingCloud: CloudFileSource, @unchecked Sendable {
    private let lock = NSLock()
    private var downloaded = false
    var isDownloaded: Bool { lock.withLock { downloaded } }
    func finish() { lock.withLock { downloaded = true } }

    private var requests = 0
    var requested: Bool { lock.withLock { requests > 0 } }

    func isDataless(path: String, flags: UInt32) -> Bool { path.hasSuffix("/A.md") && !isDownloaded }
    func requestDownload(of url: URL) { lock.withLock { requests += 1 } }
}

@MainActor
@Suite struct NotDownloadedNoteTests {
    @Test func aNoteThatIsNotDownloadedSaysSoAndOpensWhenItIsHere() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let cloud = DownloadingCloud()
        let session = VaultSession(
            vault: try Vault.open(at: folder.url, cloud: cloud), watcherBackend: .polling(interval: 0.1),
            dayNotifications: NotificationCenter())
        await session.start()
        defer { session.stop() }

        session.open("A.md")

        #expect(await eventually { session.note == .failed(path: "A.md", .notDownloaded) })
        #expect(session.openNote == nil)
        #expect(await eventually { cloud.requested })
        cloud.finish()
        #expect(await eventually { session.openNote?.text.contains("# A") == true })
    }
}
