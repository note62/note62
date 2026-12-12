import Foundation
import Testing

@testable import SyncKit

/// Removing versions of a path and keeping the history under a size (used by `note62d`, docs/13, docs/16).
@Suite struct HistoryLimitsTests {
    private func history(_ storage: InMemoryVersionHistoryStorage, clock: TestClock) -> StoredVersionHistory {
        StoredVersionHistory(
            storage: storage, deviceName: "Mac", calendar: TestDevice.utcCalendar,
            clock: { Date(timeIntervalSince1970: clock.now) })
    }

    @Test func forgetRemovesTheVersionsAndBlobsOfAMatchingPath() async throws {
        let clock = TestClock(start: 1_800_000_000)
        let storage = InMemoryVersionHistoryStorage()
        let history = history(storage, clock: clock)
        try await history.preserve(path: "Tajne.md", data: Data("secret".utf8), reason: .replacedByAgent)
        try await history.preserve(path: "Jine.md", data: Data("other".utf8), reason: .replacedByAgent)
        let removed = try await history.forget { $0 == "Tajne.md" }
        #expect(removed == 1)
        #expect(try await history.paths() == ["Jine.md"])
        let blobs = try await storage.blobHashes()
        #expect(blobs.count == 1)
    }

    @Test func trimDropsTheOldestVersionsFirstAndKeepsWhatIsProtected() async throws {
        let clock = TestClock(start: 1_800_000_000)
        let history = history(InMemoryVersionHistoryStorage(), clock: clock)
        for index in 1...4 {
            try await history.preserve(
                path: "a.md", data: Data(repeating: UInt8(index), count: 100), reason: .replacedByAgent)
            clock.advance(by: 60)
        }
        let newest = try #require(try await history.versions(of: "a.md").first)
        let removed = try await history.trim(toBytes: 250, protecting: [newest.id])
        #expect(removed == 2)
        let left = try await history.versions(of: "a.md")
        #expect(left.count == 2 && left.first?.id == newest.id)
        // A protected version stays even when it alone is over the limit.
        #expect(try await history.trim(toBytes: 10, protecting: [newest.id]) == 1)
        #expect(try await history.versions(of: "a.md").map(\.id) == [newest.id])
    }
}
