import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A downloaded file takes the time the server got it, so that it does not look edited by being downloaded (#1335),
/// and a downloaded version never looks like the one before to the index or to the scan: both compare size and time.
@Suite struct DownloadTimeTests {
    private let server = InMemoryRemoteServer()
    private let clock = TestClock()

    private func twoDevices() -> (TestDevice, TestDevice) {
        (TestDevice("a", server: server, clock: clock), TestDevice("b", server: server, clock: clock))
    }

    @Test func aFirstDownloadKeepsTheTimeOfTheServer() async throws {
        let (first, second) = twoDevices()
        await first.edit("Old.md", "text")
        try await first.sync()
        let uploaded = clock.now - 3600
        await server.setModified(uploaded, of: "Old.md")
        try await second.sync()
        #expect(try await second.local.stat("Old.md")?.modified == uploaded)
        // The recorded time is that of the file, so the next run finds nothing to do.
        let report = try await second.sync()
        #expect(report.uploaded.isEmpty && report.downloaded.isEmpty)
    }

    /// A change made while this device was away keeps its time.
    @Test func aLaterChangeOfAnotherDeviceKeepsItsTime() async throws {
        let (first, second) = twoDevices()
        await first.edit("Note.md", "one")
        try await first.sync()
        try await second.sync()
        clock.advance(by: 5000)
        await first.edit("Note.md", "two")
        try await first.sync()
        let uploaded = clock.now
        await server.setModified(uploaded, of: "Note.md")
        clock.advance(by: 5000)
        try await second.sync()
        #expect(try await second.local.stat("Note.md")?.modified == uploaded)
    }

    /// What the second device holds after a change of the same size, when the download says `time` (seconds from the
    /// time of the file it replaces).
    private func replaced(serverTime time: Double?) async throws -> (before: LocalFileInfo, after: LocalFileInfo) {
        let (first, second) = twoDevices()
        await first.edit("Note.md", "one")
        try await first.sync()
        await server.setModified(clock.now - 3600, of: "Note.md")
        try await second.sync()
        let before = try #require(try await second.local.stat("Note.md"))
        await first.edit("Note.md", "two")
        try await first.sync()
        if let time { await server.setModified(before.modified + time, of: "Note.md") }
        clock.advance(by: 5000)
        try await second.sync()
        #expect(await second.local.text("Note.md") == "two")
        let after = try #require(try await second.local.stat("Note.md"))
        return (before, after)
    }

    /// The same time, an older one, one in the future and none: the file takes the time of the download.
    @Test(arguments: [0, 0.5, -3600, 1_000_000, nil] as [Double?])
    func aTimeThatCouldHideTheChangeIsNotTaken(time: Double?) async throws {
        let (before, after) = try await replaced(serverTime: time)
        #expect(after.size == before.size)
        #expect(after.modified > before.modified)
        #expect(after.modified == clock.now)
    }

    /// A version that has just arrived on the server keeps the time of the download.
    @Test func aFreshTimeIsLeftAtNow() async throws {
        let (first, second) = twoDevices()
        await first.edit("Note.md", "text")
        try await first.sync()
        clock.advance(by: 100)
        await server.setModified(clock.now + 5, of: "Note.md")
        try await second.sync()
        #expect(try await second.local.stat("Note.md")?.modified == clock.now)
    }

    @Test func theFileStoreSetsTheTime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("time-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultLocalStore(vault: try Vault.open(at: root))
        let time = 1_700_000_000.0
        #expect(try await store.write(Data("text".utf8), to: "Note.md", expectedHash: nil, modified: time))
        #expect(try await store.stat("Note.md")?.modified == time)
    }

    @Test func theTimeOfAnHTTPAnswerIsRead() {
        #expect(WebDAVSession.lastModified(["last-modified": "Tue, 14 Nov 2023 22:13:20 GMT"]) == 1_700_000_000)
        #expect(WebDAVSession.lastModified(["last-modified": "yesterday"]) == nil)
        #expect(WebDAVSession.lastModified([:]) == nil)
    }
}
