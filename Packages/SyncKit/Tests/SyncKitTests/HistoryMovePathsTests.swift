import Foundation
import Testing

@testable import SyncKit

/// The versions follow a note that was renamed or moved (`StoredVersionHistory.movePaths`, docs/06 "Historie verzí").
@Suite struct HistoryMovePathsTests {
    private func history() -> StoredVersionHistory {
        history(InMemoryVersionHistoryStorage())
    }

    private func history(_ storage: any VersionHistoryStorage) -> StoredVersionHistory {
        StoredVersionHistory(storage: storage, deviceName: "Mac", calendar: TestDevice.utcCalendar)
    }

    private func keep(_ history: StoredVersionHistory, _ path: String, _ text: String) async throws {
        try await history.preserve(path: path, data: Data(text.utf8), reason: .replacedByAgent)
    }

    @Test func renamedNoteKeepsItsVersionsUnderTheNewPath() async throws {
        let history = history()
        try await keep(history, "a.md", "one")
        try await keep(history, "b.md", "other")
        let old = try await history.versions(of: "a.md")

        let changed = try await history.movePaths { $0 == "a.md" ? "c.md" : nil }

        #expect(changed == 1)
        #expect(try await history.versions(of: "a.md").isEmpty)
        let moved = try await history.versions(of: "c.md")
        #expect(moved.map(\.id) == old.map(\.id))
        #expect(try await history.data(for: moved[0]) == Data("one".utf8))
        #expect(try await history.versions(of: "b.md").count == 1)
    }

    @Test func versionsOfEveryNoteInARenamedFolderMove() async throws {
        let history = history()
        try await keep(history, "Old/a.md", "one")
        try await keep(history, "Old/Sub/b.md", "two")
        try await keep(history, "Older/c.md", "three")
        try await history.movePaths { path in
            path.hasPrefix("Old/") ? "New/" + path.dropFirst("Old/".count) : nil
        }
        #expect(try await history.paths() == ["New/Sub/b.md", "New/a.md", "Older/c.md"])
    }

    @Test func movingBackGivesTheVersionsBackTheirPath() async throws {
        let history = history()
        try await keep(history, "a.md", "one")
        try await history.movePaths { $0 == "a.md" ? "Dir/a.md" : nil }
        try await history.movePaths { $0 == "Dir/a.md" ? "a.md" : nil }
        #expect(try await history.paths() == ["a.md"])
        #expect(try await history.versions(of: "a.md").count == 1)
    }

    @Test func versionsOfTheTargetPathStayWhenAnotherNoteIsMovedOverIt() async throws {
        let history = history()
        try await keep(history, "a.md", "from a")
        try await keep(history, "b.md", "from b")
        try await history.movePaths { $0 == "a.md" ? "b.md" : nil }
        let both = try await history.versions(of: "b.md")
        #expect(both.count == 2)
        var texts: Set<Data> = []
        for version in both { texts.insert(try await history.data(for: version)) }
        #expect(texts == [Data("from a".utf8), Data("from b".utf8)])
    }

    @Test func theNewPathsSurviveANewInstanceOverTheSameStorage() async throws {
        let storage = InMemoryVersionHistoryStorage()
        let first = history(storage)
        try await keep(first, "a.md", "one")
        try await first.movePaths { $0 == "a.md" ? "z.md" : nil }
        #expect(try await history(storage).paths() == ["z.md"])
    }

    @Test func nothingIsWrittenWhenNoPathChanges() async throws {
        let history = history()
        try await keep(history, "a.md", "one")
        #expect(try await history.movePaths { _ in nil } == 0)
        #expect(try await history.movePaths { $0 } == 0)
    }

    @Test func aMoveMadeBySynchronizationMovesTheVersionsOfAFileAndOfAFolder() async throws {
        let history = history()
        try await keep(history, "a.md", "one")
        try await keep(history, "Dir/b.md", "two")
        try await keep(history, "Dirt/c.md", "three")
        await history.moved(from: "a.md", to: "A.md")
        await history.moved(from: "Dir", to: "New")
        #expect(try await history.paths() == ["A.md", "Dirt/c.md", "New/b.md"])
    }

    @Test func aRenameMadeOnTheServerAndAppliedBySynchronizationBringsTheVersionsAlong() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock(start: 1_800_000_000)
        let mac = TestDevice("Mac", server: server, clock: clock)
        try await mac.versions.preserve(path: "a.md", data: Data("older".utf8), reason: .replacedByAgent)
        await mac.edit("a.md", "one\n")
        try await mac.sync()
        _ = try await InMemorySyncAdapter(server: server, capabilities: .full).move(from: "a.md", to: "A.md")
        try await mac.sync()
        #expect(try await mac.versions.paths() == ["A.md"])
    }

    @Test func aLockedNoteIsForgottenByItsNewPathNotItsOld() async throws {
        let history = history()
        try await keep(history, "a.md", "one")
        try await history.movePaths { $0 == "a.md" ? "Dir/a.md" : nil }
        #expect(try await history.forget { $0 == "Dir/a.md" } == 1)
        #expect(try await history.paths().isEmpty)
    }
}
