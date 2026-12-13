import Foundation
import Testing
import VaultKit

@testable import Note62dKit

/// The version of a folder follows every change below it (docs/13): tested on the store, without a clock and without
/// relying on what the file system does with the times of a folder.
struct FolderVersionsTests {
    private static let folders = ["", "a", "a/b", "a/b/sub", "x", "x/y", "x/y/sub"]

    /// A vault with two separate branches (`a/b/sub`, `x/y/sub`), followed by the store.
    private func prepared(folderVersions: FolderVersions = FolderVersions()) throws -> (URL, DAVStore) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("n62-versions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Env.write(root, "top.md", "top")
        try Env.write(root, "a/d.md", "d")
        try Env.write(root, "a/b/c.md", "c")
        try Env.write(root, "a/b/sub/f.md", "f")
        try Env.write(root, "x/y/sub/g.md", "g")
        let store = DAVStore(root: root, folderVersions: folderVersions)
        store.folderVersions.setFollowing(true)
        return (root, store)
    }

    private func tags(_ store: DAVStore, _ paths: [String] = Self.folders) async throws -> [String: String] {
        var result: [String: String] = [:]
        for path in paths {
            let entry = try await store.lookup(path)
            result[path] = try #require(entry).etag
        }
        return result
    }

    private func put(_ store: DAVStore, _ path: String, _ text: String) async throws {
        let upload = try await store.beginUpload(path)
        try await store.append(upload, Data(text.utf8), limit: 1000)
        _ = try await store.commit(upload, condition: .none)
    }

    /// The part of a version that counts the changes (not the time and inode of the folder, which can stay the same
    /// within one tick of the clock of the file system).
    private static func numbers(_ store: DAVStore, _ paths: [String]) async throws -> [String: UInt64] {
        var result: [String: UInt64] = [:]
        for path in paths {
            let found = try await store.lookup(path)
            let entry = try #require(found)
            let parts = entry.etag.dropFirst().split(separator: "-")
            result[path] = try #require(UInt64(parts[1], radix: 16))
        }
        return result
    }

    /// The folders whose version differs between two looks.
    private func changed(_ before: [String: String], _ after: [String: String]) -> Set<String> {
        Set(before.keys.filter { before[$0] != after[$0] })
    }

    // MARK: Stability

    @Test func nothingChangedMeansNothingNew() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try await tags(store)
        let second = try await tags(store)
        #expect(first == second)
        // A listing shows the same versions for the folders in it.
        let listed = try await store.children(of: "a").filter(\.isDirectory)
        #expect(listed.map(\.etag) == [first["a/b"]])
    }

    // MARK: What a change touches

    @Test func aFileWrittenDeepChangesEveryFolderAboveItAndNoOther() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        try await put(store, "a/b/sub/new.md", "n")
        let created = try await tags(store)
        #expect(changed(before, created) == ["", "a", "a/b", "a/b/sub"])
        try await put(store, "a/b/sub/new.md", "rewritten")
        let rewritten = try await tags(store)
        #expect(changed(created, rewritten) == ["", "a", "a/b", "a/b/sub"])
        try await store.delete("a/b/sub/new.md", condition: .none)
        let deleted = try await tags(store)
        #expect(changed(rewritten, deleted) == ["", "a", "a/b", "a/b/sub"])
        // No version comes back: the folder is as it was at the start, but it is not the same version.
        #expect(deleted["a/b/sub"] != before["a/b/sub"] && deleted["a/b/sub"] != created["a/b/sub"])
    }

    @Test func aFolderMadeAndDeletedChangesTheFoldersAround() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        try await store.makeFolder("x/y/sub/deeper")
        let made = try await tags(store, Self.folders + ["x/y/sub/deeper"])
        #expect(changed(before, made) == ["", "x", "x/y", "x/y/sub"])
        try await store.delete("x/y/sub/deeper", condition: .none)
        try await store.makeFolder("x/y/sub/deeper")
        let again = try await tags(store, Self.folders + ["x/y/sub/deeper"])
        #expect(again["x/y/sub/deeper"] != made["x/y/sub/deeper"])
    }

    @Test func aFolderDeletedWithEverythingInItChangesTheFoldersAbove() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        try await store.delete("a/b", condition: .none)
        let after = try await tags(store, ["", "a", "x", "x/y", "x/y/sub"])
        #expect(changed(before.filter { after[$0.key] != nil }, after) == ["", "a"])
        try await store.makeFolder("a/b")
        try await store.makeFolder("a/b/sub")
        let remade = try await tags(store, ["a/b", "a/b/sub"])
        #expect(remade["a/b"] != before["a/b"] && remade["a/b/sub"] != before["a/b/sub"])
    }

    @Test func aMoveChangesEveryFolderAboveTheSourceAndTheTarget() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        _ = try await store.move(from: "a/b/c.md", to: "x/y/sub/c.md", overwrite: false)
        let moved = try await tags(store)
        #expect(changed(before, moved) == ["", "a", "a/b", "x", "x/y", "x/y/sub"])
        #expect(moved["a/b/sub"] == before["a/b/sub"])
    }

    @Test func aFolderMovedOverAnotherChangesEverythingThatWasInTheOldOne() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        // `a/b/sub` takes the place of `x/y/sub`, with other content: the same name, a version never seen.
        _ = try await store.move(from: "a/b/sub", to: "x/y/sub", overwrite: true)
        let after = try await tags(store, ["", "a", "a/b", "x", "x/y", "x/y/sub"])
        #expect(after["x/y/sub"] != before["x/y/sub"])
        #expect(changed(before.filter { after[$0.key] != nil }, after) == ["", "a", "a/b", "x", "x/y", "x/y/sub"])
        // The old place is made again as a new folder: not equal to what it was.
        try await store.makeFolder("a/b/sub")
        let remade = try await tags(store, ["a/b/sub"])
        #expect(remade["a/b/sub"] != before["a/b/sub"])
    }

    @Test func aRenamedFolderTakesNoVersionItHadBefore() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        _ = try await store.move(from: "a/b", to: "a/renamed", overwrite: false)
        let after = try await tags(store, ["", "a", "a/renamed", "a/renamed/sub"])
        #expect(Set(before.values).isDisjoint(with: Set(after.values)))
        // The old name is gone, and when it is made again it is not what it was.
        try await store.makeFolder("a/b")
        let again = try await tags(store, ["a/b"])
        #expect(again["a/b"] != before["a/b"])
    }

    @Test func aWriteThatFailedAfterChangingSomethingIsRecordedToo() async throws {
        let root = try prepared().0
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Counter()
        // The second rename (the new folder in) fails after the old one was set aside and put back: nothing changed,
        // but a step did run, and the versions say "changed", which only costs a look.
        let store = DAVStore(root: root, renamer: { calls.next() == 2 ? -1 : rename($0, $1) })
        store.folderVersions.setFollowing(true)
        let before = try await tags(store)
        await #expect(throws: DAVStore.Failure.self) {
            _ = try await store.move(from: "a/b/sub", to: "x/y/sub", overwrite: true)
        }
        let after = try await tags(store)
        #expect(after["x/y/sub"] != before["x/y/sub"])
    }

    // MARK: Conditions

    @Test func aFolderIsDeletedOnlyWhenItIsAsTheClientSawIt() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let seen = try await tags(store, ["a/b"])
        let tag = try #require(seen["a/b"])
        try await put(store, "a/b/sub/new.md", "n")
        await #expect(throws: DAVStore.Failure.preconditionFailed) {
            try await store.delete("a/b", condition: .matches([tag]))
        }
        let current = try await tags(store, ["a/b"])
        let latest = try #require(current["a/b"])
        try await store.delete("a/b", condition: .matches([latest]))
        let gone = try await store.lookup("a/b")
        #expect(gone == nil)
    }

    // MARK: Restart

    @Test func aRestartNeverReturnsToAVersionSeenBefore() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try await tags(store)
        try await put(store, "a/b/sub/new.md", "n")
        let second = try await tags(store)
        // The server starts again over the same folder: the counting starts again, the versions do not repeat.
        let restarted = DAVStore(root: root)
        restarted.folderVersions.setFollowing(true)
        let third = try await tags(restarted)
        #expect(Set(third.values).isDisjoint(with: Set(first.values).union(second.values)))
        // And they are stable from there on.
        let fourth = try await tags(restarted)
        #expect(third == fourth)
    }

    // MARK: Following

    @Test func nothingIsTrustedWhileTheVaultIsNotFollowed() async throws {
        let root = try prepared().0
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DAVStore(root: root)
        let first = try await tags(store)
        let second = try await tags(store)
        #expect(changed(first, second) == Set(Self.folders))
        // From the moment it is followed they are stable, and the time before is not forgotten: a version given out
        // while nobody followed is not the one after.
        store.folderVersions.setFollowing(true)
        let third = try await tags(store)
        let fourth = try await tags(store)
        #expect(third == fourth)
        #expect(Set(third.values).isDisjoint(with: Set(first.values).union(second.values)))
        // The following ends (the watcher failed): changes made meanwhile are not known, so nothing is trusted.
        store.folderVersions.setFollowing(false)
        let fifth = try await tags(store)
        let sixth = try await tags(store)
        #expect(changed(fifth, sixth) == Set(Self.folders))
    }

    @Test func aVaultThatBecomesFollowedAgainIsNotTakenForUnchanged() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        store.folderVersions.setFollowing(false)
        store.folderVersions.setFollowing(true)
        let after = try await tags(store)
        #expect(changed(before, after) == Set(Self.folders))
    }

    // MARK: Changes of others

    @Test func aChangeOfAnotherProgramChangesTheFoldersAboveOnceItIsReported() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        try Env.write(root, "a/b/sub/outside.md", "o")
        // Not reported yet: the folders above the one that changed do not know.
        let unreported = try await tags(store, ["", "a", "x"])
        #expect(unreported == before.filter { ["", "a", "x"].contains($0.key) })
        store.recordExternalChange("a/b/sub/outside.md")
        let after = try await tags(store)
        #expect(changed(before, after).isSuperset(of: ["", "a", "a/b", "a/b/sub"]))
        #expect(after["x"] == before["x"] && after["x/y"] == before["x/y"] && after["x/y/sub"] == before["x/y/sub"])
    }

    @Test func aReportOfAFolderOrOfSomethingGoneReachesEverythingBelow() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        try FileManager.default.removeItem(at: root.appendingPathComponent("a/b/c.md"))
        store.recordExternalChange("a/b/c.md")  // gone: it cannot be said to be a file
        let afterFile = try await tags(store)
        #expect(changed(before, afterFile).isSuperset(of: ["", "a", "a/b"]))
        store.recordExternalChange("x/y", subtree: true)
        let afterFolder = try await tags(store)
        #expect(afterFolder["x/y/sub"] != afterFile["x/y/sub"] && afterFolder["x/y"] != afterFile["x/y"])
        #expect(afterFolder["a/b/sub"] == afterFile["a/b/sub"])
    }

    @Test func lostEventsMakeEverythingChanged() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        store.folderVersions.changedEverything()
        let after = try await tags(store)
        #expect(changed(before, after) == Set(Self.folders))
    }

    @Test func anAgentWriteThatSaysNothingOfWhereItWroteChangesEverything() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        try await store.exclusively { try Env.write(root, "x/y/sub/agent.md", "a") }
        let after = try await tags(store)
        #expect(changed(before, after) == Set(Self.folders))
    }

    @Test func aFolderThatDiffersOnlyInCaseIsTheSameFolder() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        // A client that spells the path in another case (a volume that ignores it) is still seen.
        store.recordExternalChange("A/B/Sub/other.md", subtree: true)
        let after = try await tags(store)
        #expect(after["a/b/sub"] != before["a/b/sub"] && after["a"] != before["a"])
    }

    // MARK: Memory

    @Test func tooManyRememberedFoldersEndInEverythingChanged() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await tags(store)
        for index in 0..<FolderVersions.capacity { store.folderVersions.changed(subtree: ["gone", "\(index)"]) }
        let after = try await tags(store)
        #expect(changed(before, after) == Set(Self.folders))
        // Still working afterwards: a change is seen as before.
        store.folderVersions.changed(file: ["x", "y", "sub", "late.md"])
        let late = try await tags(store)
        #expect(changed(after, late) == ["", "x", "x/y", "x/y/sub"])
    }

    // MARK: Concurrency

    @Test func aFinishedWriteIsNeverFollowedByAnOldVersion() async throws {
        let (root, store) = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = (0..<6).map { "x/y/sub/w\($0)" }
        for folder in folders { try await store.makeFolder(folder) }
        // Six writers, each in a folder of its own and all below the same ancestors. After every write of one the
        // versions of that folder and of the folders above it that it then reads are not those it read before.
        let failures = try await withThrowingTaskGroup(of: [String].self) { group in
            for folder in folders {
                group.addTask {
                    var problems: [String] = []
                    for round in 0..<15 {
                        let before = try await Self.numbers(store, [folder, "x/y/sub", "x", ""])
                        try await self.put(store, folder + "/f.md", "round \(round)")
                        let after = try await Self.numbers(store, [folder, "x/y/sub", "x", ""])
                        for (path, number) in before where after[path] ?? 0 <= number {
                            problems.append("\(path) kept its number after a write to \(folder), round \(round)")
                        }
                    }
                    return problems
                }
            }
            var all: [String] = []
            for try await problems in group { all += problems }
            return all
        }
        #expect(failures.isEmpty, "\(failures)")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        number += 1
        return number
    }
}
