import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct HistoryTests {
    private static let day: Double = 86400
    private static let start: Double = 1_800_000_000  // 2027-01-15 08:00 UTC

    private func history(
        _ storage: any VersionHistoryStorage = InMemoryVersionHistoryStorage(), clock: TestClock,
        retention: HistoryRetention = .standard
    ) -> StoredVersionHistory {
        StoredVersionHistory(
            storage: storage, deviceName: "Mac", retention: retention, calendar: TestDevice.utcCalendar,
            clock: { Date(timeIntervalSince1970: clock.now) })
    }

    // MARK: Recording

    @Test func preserveStoresAndListsVersionsNewestFirst() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        try await history.preserve(path: "a.md", data: Data("one".utf8), reason: .replacedByRemote)
        clock.advance(by: 60)
        try await history.preserve(path: "a.md", data: Data("two".utf8), reason: .deletedByRemote)
        let versions = try await history.versions(of: "a.md")
        #expect(versions.map(\.reason) == [.deletedByRemote, .replacedByRemote])
        #expect(versions.map(\.device) == ["Mac", "Mac"])
        #expect(versions.map(\.size) == [3, 3])
        #expect(try await history.data(for: versions[1]) == Data("one".utf8))
        #expect(try await history.paths() == ["a.md"])
        #expect(try await history.versions(of: "other.md").isEmpty)
    }

    @Test func sameContentIsNotRecordedTwiceInARowAndIsStoredOnce() async throws {
        let clock = TestClock(start: Self.start)
        let storage = InMemoryVersionHistoryStorage()
        let history = history(storage, clock: clock)
        try await history.preserve(path: "a.md", data: Data("same".utf8), reason: .replacedByRemote)
        try await history.preserve(path: "a.md", data: Data("same".utf8), reason: .replacedByRemote)
        try await history.preserve(path: "b.md", data: Data("same".utf8), reason: .replacedByRemote)
        #expect(try await history.versions(of: "a.md").count == 1)
        #expect(try await history.versions(of: "b.md").count == 1)
        let blobs = try await storage.blobHashes()
        #expect(blobs.count == 1)  // deduplicated by hash
    }

    @Test func saveSnapshotsAreLimitedToOnePerTenMinutes() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        #expect(try await history.recordSave(path: "a.md", data: Data("1".utf8)) != nil)
        clock.advance(by: 300)
        #expect(try await history.recordSave(path: "a.md", data: Data("2".utf8)) == nil)
        #expect(try await history.recordSave(path: "b.md", data: Data("1".utf8)) != nil)  // per file
        clock.advance(by: 301)
        #expect(try await history.recordSave(path: "a.md", data: Data("3".utf8)) != nil)
        #expect(try await history.versions(of: "a.md").map(\.reason) == [.saved, .saved])
    }

    @Test func missingVersionIsAnError() async throws {
        let history = history(clock: TestClock(start: Self.start))
        let ghost = HistoryVersion(
            id: "nope", path: "a.md", hash: "0", size: 0, date: 0, reason: .saved, device: "Mac")
        await #expect(throws: HistoryError.versionNotFound("nope")) { try await history.data(for: ghost) }
    }

    // MARK: Retention

    /// All versions for 7 days, one a day until 30 days, one a week until a year, then nothing.
    @Test func retentionThinsOutByAge() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        // Written oldest first, at these ages (in days) before "now". Distinct content for each.
        let ages: [Double] = [
            400, 399.5,  // older than a year: both go
            200.1, 200.0, 199.9,  // one week bucket: 200.0 days is a Friday .. same week as the neighbours
            100, 60,  // two different weeks
            25.2, 25.1,  // same day
            24.0,  // the day after
            10,  // daily range, alone
            6.9, 6.8, 6.7, 3, 0.5,  // all kept
        ]
        let now = Self.start + 400 * Self.day
        var written: [Double: String] = [:]
        for age in ages {
            clock.advance(by: (now - age * Self.day) - clock.now)
            let text = "version \(age)"
            written[age] = text
            try await history.preserve(path: "a.md", data: Data(text.utf8), reason: .saved)
        }
        clock.advance(by: now - clock.now)
        _ = try await history.prune()
        let kept = try await history.versions(of: "a.md")
        let keptTexts = Set(
            try await kept.asyncMap { String(bytes: try await history.data(for: $0), encoding: .utf8) ?? "" })
        // Everything of the last 7 days stays.
        for age in [6.9, 6.8, 6.7, 3, 0.5] { #expect(keptTexts.contains("version \(age)")) }
        // Nothing older than a year.
        for age in [400.0, 399.5] { #expect(!keptTexts.contains("version \(age)")) }
        // One per day in the daily range: of the two versions of the same day only the newer stays.
        #expect(keptTexts.contains("version 25.1"))
        #expect(!keptTexts.contains("version 25.2"))
        #expect(keptTexts.contains("version 24.0"))
        #expect(keptTexts.contains("version 10.0"))
        // One per week in the weekly range: 60 and 100 days old are in different weeks and stay.
        #expect(keptTexts.contains("version 60.0") && keptTexts.contains("version 100.0"))
        // Of three versions within a day and a half at 200 days, no more than one per calendar week stays.
        let weekly = keptTexts.filter { $0.hasPrefix("version 200") || $0.hasPrefix("version 199") }
        #expect(weekly.count >= 1 && weekly.count <= 2)
        #expect(weekly.contains("version 199.9"))  // the newest of its week always stays
    }

    @Test func prunedContentIsDeletedOnlyWhenNothingUsesIt() async throws {
        let clock = TestClock(start: Self.start)
        let storage = InMemoryVersionHistoryStorage()
        let history = history(
            storage, clock: clock, retention: HistoryRetention(keepAllDays: 1, dailyUntilDays: 2, weeklyUntilDays: 3))
        try await history.preserve(path: "old.md", data: Data("shared".utf8), reason: .saved)
        clock.advance(by: 10 * Self.day)
        try await history.preserve(path: "new.md", data: Data("shared".utf8), reason: .saved)  // same content, newer
        try await history.preserve(path: "old.md", data: Data("fresh".utf8), reason: .saved)
        _ = try await history.prune()
        #expect(try await history.versions(of: "old.md").count == 1)  // the old one went
        let blobs = try await storage.blobHashes()
        #expect(blobs.count == 2)  // "shared" stays for new.md, "fresh" for old.md
        let shared = try #require(try await history.versions(of: "new.md").first)
        #expect(try await history.data(for: shared) == Data("shared".utf8))
    }

    @Test func prunesAutomaticallyAtMostOncePerHour() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(
            clock: clock, retention: HistoryRetention(keepAllDays: 1, dailyUntilDays: 2, weeklyUntilDays: 3))
        try await history.preserve(path: "a.md", data: Data("1".utf8), reason: .saved)
        clock.advance(by: 5 * Self.day)
        try await history.preserve(path: "a.md", data: Data("2".utf8), reason: .saved)
        #expect(try await history.versions(of: "a.md").count == 1)  // the first one was thinned out by the write
    }

    @Test func historyOfADeletedFileSurvivesWhileItIsInsideTheRetention() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        try await history.preserve(path: "gone.md", data: Data("last words".utf8), reason: .deletedByRemote)
        clock.advance(by: 20 * Self.day)
        _ = try await history.prune()
        #expect(try await history.paths() == ["gone.md"])
    }

    // MARK: Storage on disk

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func historyOnDiskSurvivesARestart() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(start: Self.start)
        let first = history(FileVersionHistoryStorage(directory: directory), clock: clock)
        try await first.preserve(path: "Notes/a.md", data: Data("kept".utf8), reason: .replacedByRemote)
        let second = history(FileVersionHistoryStorage(directory: directory), clock: clock)
        let version = try #require(try await second.versions(of: "Notes/a.md").first)
        #expect(try await second.data(for: version) == Data("kept".utf8))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.json").path))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("blobs/\(version.hash)").path))
    }

    /// The name of a client is kept with the version; an index without it (an older app) reads as before.
    @Test func theClientOfAVersionSurvivesARestart() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(start: Self.start)
        let first = history(FileVersionHistoryStorage(directory: directory), clock: clock)
        try await first.preserve(path: "a.md", data: Data("one".utf8), reason: .replacedByAgent)
        let index = directory.appendingPathComponent("index.json")
        #expect(try String(contentsOf: index, encoding: .utf8).contains("client") == false)
        clock.advance(by: 60)
        try await first.preserve(
            path: "a.md", data: Data("two".utf8), reason: .replacedByAgent, client: "Raycast")
        let second = history(FileVersionHistoryStorage(directory: directory), clock: clock)
        #expect(try await second.versions(of: "a.md").map(\.client) == ["Raycast", nil])
    }

    /// The text a client replaces is often a version of the editor already: who replaced it is still kept.
    @Test func theClientIsKeptAlsoWhenTheTextIsAVersionAlready() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(InMemoryVersionHistoryStorage(), clock: clock)
        let text = Data("one".utf8)
        try await history.recordSave(path: "a.md", data: text)
        for client in ["Raycast", "Raycast", "Other", nil] {
            clock.advance(by: 60)
            try await history.preserve(path: "a.md", data: text, reason: .replacedByAgent, client: client)
        }
        let versions = try await history.versions(of: "a.md")
        #expect(versions.map(\.client) == [nil, "Other", "Raycast", nil])
        #expect(versions.map(\.reason) == [.replacedByAgent, .replacedByAgent, .replacedByAgent, .saved])
        // Any other reason, and the agent after the editor, do not add the same text again.
        clock.advance(by: 60)
        try await history.preserve(path: "a.md", data: text, reason: .replacedByRemote)
        try await history.preserve(path: "a.md", data: text, reason: .replacedByAgent)
        #expect(try await history.versions(of: "a.md").count == 4)
    }

    @Test func aNewerOrDamagedIndexIsAnErrorAndIsNeverReplaced() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = FileVersionHistoryStorage(directory: directory)
        var newer = HistoryIndex()
        newer.formatVersion = HistoryIndex.currentFormatVersion + 1
        try await storage.saveIndex(newer)
        let clock = TestClock(start: Self.start)
        let history = history(storage, clock: clock)
        await #expect(throws: HistoryIndexError.unsupportedFormatVersion(2)) {
            try await history.preserve(path: "a.md", data: Data("x".utf8), reason: .saved)
        }
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("index.json"))
        let damaged = self.history(FileVersionHistoryStorage(directory: directory), clock: clock)
        await #expect(throws: (any Error).self) {
            try await damaged.preserve(path: "a.md", data: Data("x".utf8), reason: .saved)
        }
        #expect(try String(contentsOf: directory.appendingPathComponent("index.json"), encoding: .utf8) == "{ not json")
    }

    @Test func deleteAllRemovesEverythingOnlyOnRequest() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(start: Self.start)
        let history = history(FileVersionHistoryStorage(directory: directory), clock: clock)
        try await history.preserve(path: "a.md", data: Data("x".utf8), reason: .saved)
        try await history.deleteAll()
        #expect(try await history.paths().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.json").path))
    }

    @Test func supportFoldersAreOutsideTheVault() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let support = URL(fileURLWithPath: "/Library/Application Support")
        #expect(
            VaultSupportFolders.history(applicationSupport: support, vaultID: id).path
                == "/Library/Application Support/Note62/11111111-2222-3333-4444-555555555555/history")
        #expect(VaultSupportFolders.sync(applicationSupport: support, vaultID: id).lastPathComponent == "sync")
    }

    // MARK: Restore

    @Test func restoreReplacesTheFileAndKeepsTheReplacedVersion() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        let local = InMemoryLocalStore(clock: clock)
        try await history.preserve(path: "a.md", data: Data("old\n".utf8), reason: .replacedByRemote)
        let old = try #require(try await history.versions(of: "a.md").first)
        await local.put("a.md", "current\n")
        clock.advance(by: 5)
        let path = try await VersionRestorer(history: history, local: local).restore(old)
        #expect(path == "a.md")
        #expect(await local.text("a.md") == "old\n")
        let reasons = try await history.versions(of: "a.md").map(\.reason)
        #expect(reasons == [.beforeRestore, .replacedByRemote])
        // A restore is undone by restoring the version it saved.
        let before = try #require(try await history.versions(of: "a.md").first)
        try await VersionRestorer(history: history, local: local).restore(before)
        #expect(await local.text("a.md") == "current\n")
    }

    @Test func restoreBringsBackADeletedFileAndCanChoosePath() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        let local = InMemoryLocalStore(clock: clock)
        try await history.preserve(path: "Notes/gone.md", data: Data("back\n".utf8), reason: .deletedByRemote)
        let version = try #require(try await history.versions(of: "Notes/gone.md").first)
        let restorer = VersionRestorer(history: history, local: local)
        #expect(try await restorer.restore(version) == "Notes/gone.md")
        #expect(await local.text("Notes/gone.md") == "back\n")
        #expect(try await restorer.restore(version, to: "Elsewhere/x.md") == "Elsewhere/x.md")
        #expect(await local.text("Elsewhere/x.md") == "back\n")
    }

    @Test func restoreOfTheCurrentContentChangesNothing() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "same\n")
        try await history.preserve(path: "a.md", data: Data("same\n".utf8), reason: .saved)
        let version = try #require(try await history.versions(of: "a.md").first)
        try await VersionRestorer(history: history, local: local).restore(version)
        #expect(try await history.versions(of: "a.md").count == 1)
    }

    @Test func restoreNeverOverwritesAFileThatChangedMeanwhile() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        let local = InMemoryLocalStore(clock: clock)
        try await history.preserve(path: "a.md", data: Data("old\n".utf8), reason: .replacedByRemote)
        let version = try #require(try await history.versions(of: "a.md").first)
        await local.put("a.md", "current\n")
        let once = OnceFlag()
        await local.setBeforeOperation { store, operation in
            if operation == "write", once.take() { await store.put("a.md", "typed in the meantime\n") }
        }
        await #expect(throws: HistoryError.changedMeanwhile("a.md")) {
            try await VersionRestorer(history: history, local: local).restore(version)
        }
        #expect(await local.text("a.md") == "typed in the meantime\n")
        // What was replaced is in the history in any case: the state before the attempt.
        #expect(try await history.versions(of: "a.md").contains { $0.reason == .beforeRestore })
    }

    @Test func restoreAsCopyLeavesTheFileAlone() async throws {
        let clock = TestClock(start: Self.start)
        let history = history(clock: clock)
        let local = InMemoryLocalStore(clock: clock)
        await local.put("Notes/a.md", "current\n")
        try await history.preserve(path: "Notes/a.md", data: Data("old\n".utf8), reason: .replacedByRemote)
        let version = try #require(try await history.versions(of: "Notes/a.md").first)
        let restorer = VersionRestorer(history: history, local: local)
        let utc = try #require(TimeZone(identifier: "UTC"))
        let copy = try await restorer.restoreAsCopy(version, timeZone: utc)
        #expect(copy == "Notes/a (verze 2027-01-15 0800).md")
        let second = try await restorer.restoreAsCopy(version, timeZone: utc)
        #expect(second == "Notes/a (verze 2027-01-15 0800 2).md")
        #expect(await local.text("Notes/a.md") == "current\n")
        #expect(await local.text(copy) == "old\n")
    }

    // MARK: Trash

    private func vault() throws -> (Vault, URL) {
        let directory = try temporaryDirectory()
        return (try Vault.open(at: directory), directory)
    }

    @Test func trashListsRestoresAndNeverOverwrites() throws {
        let (vault, directory) = try vault()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.writeNote("one\n", to: "Notes/a.md")
        try vault.moveToTrash("Notes/a.md")
        let trash = VaultTrash(vault: vault)
        let items = try trash.items()
        #expect(items.map(\.trashPath) == [".trash/Notes/a.md"])
        #expect(items.first?.originalPath == "Notes/a.md")
        #expect(items.first?.size == 4)

        try vault.writeNote("new file at the old place\n", to: "Notes/a.md")  // the name is taken again
        let restored = try trash.restore(try #require(items.first))
        #expect(restored == "Notes/a (obnoveno).md")
        #expect(try vault.readNote(at: "Notes/a.md") == "new file at the old place\n")
        #expect(try vault.readNote(at: "Notes/a (obnoveno).md") == "one\n")
        #expect(try trash.items().isEmpty)
    }

    @Test func trashIsEmptiedAfterThirtyDays() throws {
        let (vault, directory) = try vault()
        defer { try? FileManager.default.removeItem(at: directory) }
        try vault.writeNote("x\n", to: "Deep/er/a.md")
        try vault.moveToTrash("Deep/er/a.md")
        let trash = VaultTrash(vault: vault)
        #expect(try trash.emptyExpired(now: Date().addingTimeInterval(29 * 86400)) == 0)
        #expect(try trash.items().count == 1)
        #expect(try trash.emptyExpired(now: Date().addingTimeInterval(31 * 86400)) == 1)
        #expect(try trash.items().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".trash/Deep").path))
    }

    @Test func syncDeletionGoesToTheTrashAndTheHistoryAndCanComeBack() async throws {
        let (vault, directory) = try vault()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(start: Self.start)
        let server = InMemoryRemoteServer()
        let history = history(clock: clock)
        let engine = SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: InMemorySyncAdapter(server: server),
            storage: InMemoryStateStorage(), history: history, options: SyncOptions(deviceName: "Mac"),
            clock: { clock.now })
        await server.put("Notes/a.md", "from the server\n")
        await server.put("stays.md", "stays\n")
        try await engine.sync()
        clock.advance(by: 10)
        await server.remove("Notes/a.md")
        let report = try await engine.sync()
        #expect(report.deletedLocal == ["Notes/a.md"])
        let trash = VaultTrash(vault: vault)
        let item = try #require(try trash.items().first)
        #expect(item.originalPath == "Notes/a.md")
        let version = try #require(try await history.versions(of: "Notes/a.md").first)
        #expect(version.reason == .deletedByRemote)
        #expect(try await history.data(for: version) == Data("from the server\n".utf8))

        try trash.restore(item)
        clock.advance(by: 10)
        let again = try await engine.sync()  // the restored file is a new local file and goes back to the server
        #expect(again.uploaded == ["Notes/a.md"])
        #expect(await server.text("Notes/a.md") == "from the server\n")
    }
}

extension Sequence {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var result: [T] = []
        for element in self { result.append(try await transform(element)) }
        return result
    }
}
