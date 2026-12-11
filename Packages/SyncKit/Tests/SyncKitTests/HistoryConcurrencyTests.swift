import Foundation
import Testing

@testable import SyncKit

/// Storage that suspends in every write, so concurrent callers interleave at the `await`.
private struct SlowStorage: VersionHistoryStorage {
    let base = InMemoryVersionHistoryStorage()
    func loadIndex() async throws -> HistoryIndex? { await base.loadIndex() }
    func saveIndex(_ index: HistoryIndex) async throws {
        try await Task.sleep(for: .milliseconds(20))
        await base.saveIndex(index)
    }
    func blob(hash: String) async throws -> Data? { await base.blob(hash: hash) }
    func saveBlob(_ data: Data, hash: String) async throws {
        try await Task.sleep(for: .milliseconds(20))
        await base.saveBlob(data, hash: hash)
    }
    func deleteBlob(hash: String) async throws { await base.deleteBlob(hash: hash) }
    func blobHashes() async throws -> Set<String> { await base.blobHashes() }
    func deleteEverything() async throws { await base.deleteEverything() }
}

@Suite struct HistoryConcurrencyTests {
    @Test func concurrentMutationsDoNotLoseVersions() async throws {
        let history = StoredVersionHistory(storage: SlowStorage(), deviceName: "Mac")
        async let first: Void = history.preserve(path: "a.md", data: Data("a".utf8), reason: .replacedByRemote)
        async let second: Void = history.preserve(path: "b.md", data: Data("b".utf8), reason: .replacedByRemote)
        async let third = history.recordSave(path: "c.md", data: Data("c".utf8))
        _ = try await (first, second, third)
        #expect(try await history.paths() == ["a.md", "b.md", "c.md"])
    }

    @Test func anExpiredSnapshotOfTheSameContentIsRefreshedBeforeItIsPruned() async throws {
        let clock = TestClock()
        let history = StoredVersionHistory(
            storage: InMemoryVersionHistoryStorage(), deviceName: "Mac",
            clock: { [clock] in Date(timeIntervalSince1970: clock.now) })
        let data = Data("old note\n".utf8)
        try await history.preserve(path: "a.md", data: data, reason: .replacedByRemote)
        clock.advance(by: 400 * 86400)
        try await history.preserve(path: "a.md", data: data, reason: .replacedByRemote)
        let versions = try await history.versions(of: "a.md")
        #expect(versions.count == 1)
        let latest = try #require(versions.first)
        #expect(try await history.data(for: latest) == data)
    }
}
