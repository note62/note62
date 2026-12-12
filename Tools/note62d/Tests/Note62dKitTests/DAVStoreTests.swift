import Foundation
import Testing
import VaultKit

@testable import Note62dKit

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    private var messages: [String] = []

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        number += 1
        return number
    }

    func add(_ message: String) {
        lock.lock()
        messages.append(message)
        lock.unlock()
    }

    var log: String {
        lock.lock()
        defer { lock.unlock() }
        return messages.joined(separator: "\n")
    }
}

private func folder() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("n62-store-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func put(_ root: URL, _ path: String, _ text: String) throws {
    try Env.write(root, path, text)
}

private func text(_ root: URL, _ path: String) -> String? {
    try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}

private func names(_ root: URL, _ path: String = "") -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(path).path)) ?? []).sorted()
}

struct DAVStoreReplaceTests {
    private func prepared() throws -> URL {
        let root = try folder()
        try put(root, "old/gone.md", "old")
        try put(root, "new/kept.md", "new")
        return root
    }

    @Test func aFolderThatCouldNotBeMovedInIsPutBack() async throws {
        let root = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Counter()
        // The first rename sets the old folder aside, the second would move the new one in: it fails.
        let store = DAVStore(
            root: root,
            renamer: { calls.next() == 2 ? -1 : rename($0, $1) })
        await #expect(throws: DAVStore.Failure.self) {
            _ = try await store.move(from: "new", to: "old", overwrite: true)
        }
        #expect(text(root, "old/gone.md") == "old")
        #expect(text(root, "new/kept.md") == "new")
        #expect(names(root).allSatisfy { !$0.hasPrefix(DAVStore.temporaryPrefix) })
    }

    @Test func aFolderThatCannotBePutBackIsLoggedAndRestoredAtTheNextStart() async throws {
        let root = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let calls = Counter()
        let logged = Counter()
        // The move in fails and so does the way back.
        let store = DAVStore(
            root: root,
            renamer: { calls.next() >= 2 ? -1 : rename($0, $1) }, log: { logged.add($0) })
        await #expect(throws: DAVStore.Failure.self) {
            _ = try await store.move(from: "new", to: "old", overwrite: true)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("old").path))
        #expect(logged.log.contains("old"))
        #expect(!logged.log.contains("gone.md") && !logged.log.contains("kept"))  // a path in the vault, no content
        // The next start finds the folder set aside and the place empty: it goes back.
        let fresh = DAVStore(root: root, log: { logged.add($0) })
        fresh.removeOrphanedTemporaryFiles()
        #expect(text(root, "old/gone.md") == "old")
        #expect(names(root).allSatisfy { !$0.hasPrefix(DAVStore.temporaryPrefix) })
    }

    @Test func aFolderSetAsideIsDeletedWhenTheMoveHadWorked() async throws {
        let root = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, DAVStore.asidePrefix + "x/leftover.md", "old")
        try Data("old".utf8).write(
            to: root.appendingPathComponent(DAVStore.asidePrefix + "x" + DAVStore.asideNoteSuffix))
        DAVStore(root: root).removeOrphanedTemporaryFiles()
        // `old` exists, so the aside is the replaced one and goes away.
        #expect(text(root, "old/gone.md") == "old")
        #expect(names(root).allSatisfy { !$0.hasPrefix(DAVStore.temporaryPrefix) })
    }
}

struct DAVStoreCleanupTests {
    @Test func onlyOwnOldTemporaryFilesInTheVisiblePartAreRemoved() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, DAVStore.temporaryPrefix + "old", "x")
        try put(root, "Folder/" + DAVStore.temporaryPrefix + "old", "x")
        try put(root, ".n62tmp-vaultkit", "somebody else's")
        try put(root, ".note62/" + DAVStore.temporaryPrefix + "inside", "x")
        try put(root, "Private/" + DAVStore.temporaryPrefix + "inside", "x")
        let store = DAVStore(root: root, excludedFolders: ["Private"])
        // Fresh files may belong to an upload that is running: kept.
        store.removeOrphanedTemporaryFiles()
        #expect(text(root, DAVStore.temporaryPrefix + "old") == "x")
        // Old enough: the visible ones go, nothing else is touched.
        store.removeOrphanedTemporaryFiles(olderThan: 60, now: Date().addingTimeInterval(3600))
        #expect(text(root, DAVStore.temporaryPrefix + "old") == nil)
        #expect(text(root, "Folder/" + DAVStore.temporaryPrefix + "old") == nil)
        #expect(text(root, ".n62tmp-vaultkit") == "somebody else's")
        #expect(text(root, ".note62/" + DAVStore.temporaryPrefix + "inside") == "x")
        #expect(text(root, "Private/" + DAVStore.temporaryPrefix + "inside") == "x")
    }

    @Test func anAbortedOrOversizedUploadLeavesNothingBehind() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DAVStore(root: root)
        let aborted = try await store.beginUpload("a.md")
        try await store.append(aborted, Data("part".utf8), limit: 100)
        await store.abort(aborted)
        let big = try await store.beginUpload("b.md")
        try await store.append(big, Data(count: 60), limit: 100)
        await #expect(throws: DAVStore.Failure.tooLarge) { try await store.append(big, Data(count: 60), limit: 100) }
        await store.abort(big)
        #expect(names(root).isEmpty)
    }

    @Test func aReaderThatWasNeverClosedGivesItsDescriptorBack() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, "a.md", "content")
        let store = DAVStore(root: root)
        // More than the descriptors a process may have (256 on a Mac by default): without the release it fails.
        for _ in 0..<1500 { _ = try await store.openFile("a.md") }
        #expect(try await store.openFile("a.md").entry.size == 7)
    }
}

struct DAVStoreIdentityTests {
    /// A file system that knows an alias for a folder: the identity of `Alias` is that of `Work/Private`, and the
    /// identity of `Elsewhere` is that of `Work`, which has a hidden folder inside.
    private func store(_ root: URL) -> DAVStore {
        let hiddenID = DAVStore.systemIdentity(root.appendingPathComponent("Work/Private"))
        let workID = DAVStore.systemIdentity(root.appendingPathComponent("Work"))
        return DAVStore(
            root: root, excludedFolders: ["Work/Private"],
            identity: { url in
                switch url.lastPathComponent {
                case "Alias": hiddenID
                case "Elsewhere": workID
                default: DAVStore.systemIdentity(url)
                }
            })
    }

    private func prepared() throws -> URL {
        let root = try folder()
        try put(root, "Work/Private/s.md", "secret")
        try put(root, "Work/plain.md", "plain")
        try put(root, "Alias/x.md", "x")
        try put(root, "Elsewhere/y.md", "y")
        return root
    }

    @Test func aFolderThatIsTheHiddenOneUnderAnotherNameIsHidden() async throws {
        let root = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = store(root)
        #expect(try await store.lookup("Alias") == nil)
        #expect(try await store.lookup("Alias/x.md") == nil)
        #expect(store.isVisible("Work/plain.md") && !store.isVisible("Alias/x.md") && !store.isVisible("Work/Private"))
        await #expect(throws: DAVStore.Failure.forbidden) { _ = try await store.beginUpload("Alias/new.md") }
        let listing = try await store.children(of: "").map(\.path)
        #expect(listing.contains("Work") && listing.contains("Elsewhere") && !listing.contains("Alias"))
    }

    @Test func aFolderThatIsAnAncestorOfTheHiddenOneUnderAnotherNameCannotBeDeletedOrMoved() async throws {
        let root = try prepared()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = store(root)
        await #expect(throws: DAVStore.Failure.forbidden) { try await store.delete("Elsewhere", condition: .none) }
        await #expect(throws: DAVStore.Failure.forbidden) {
            _ = try await store.move(from: "Elsewhere", to: "Moved", overwrite: true)
        }
        #expect(text(root, "Elsewhere/y.md") == "y" && text(root, "Work/Private/s.md") == "secret")
    }
}

struct DAVStoreFailureTests {
    /// Root ignores the permissions of a folder (the CI container runs as root), so the test only runs otherwise.
    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aFolderThatCannotBeListedIsAnErrorNotAnEmptyListing() async throws {
        let root = try folder()
        defer {
            chmod(root.appendingPathComponent("Closed").path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        try put(root, "Closed/a.md", "a")
        let store = DAVStore(root: root)
        chmod(root.appendingPathComponent("Closed").path, 0o000)
        await #expect(throws: DAVStore.Failure.io("list")) { _ = try await store.children(of: "Closed") }
        // Neither is a file below it "not there".
        await #expect(throws: DAVStore.Failure.io("stat")) { _ = try await store.lookup("Closed/a.md") }
        // A path that is really missing still is.
        #expect(try await store.lookup("Nothing.md") == nil)
    }

    @Test func aVaultFolderReplacedByALinkIsRefused() async throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("vault", isDirectory: true)
        let other = base.appendingPathComponent("other", isDirectory: true)
        try put(root, "a.md", "mine")
        try put(other, "a.md", "somebody else's")
        let logged = Counter()
        let store = DAVStore(root: root, log: { logged.add($0) })
        #expect(try await store.lookup("a.md")?.size == 4)
        try FileManager.default.moveItem(at: root, to: base.appendingPathComponent("moved"))
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: other)
        await #expect(throws: DAVStore.Failure.io("the vault folder changed")) { _ = try await store.lookup("a.md") }
        await #expect(throws: DAVStore.Failure.io("the vault folder changed")) {
            _ = try await store.beginUpload("b.md")
        }
        await #expect(throws: DAVStore.Failure.io("the vault folder changed")) {
            try await store.delete("a.md", condition: .none)
        }
        #expect(text(other, "a.md") == "somebody else's" && names(other) == ["a.md"])
        #expect(!logged.log.isEmpty)
    }

    @Test func theFileBeingReceivedIsReadableByTheOwnerOnly() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, "secret.md", "old")
        chmod(root.appendingPathComponent("secret.md").path, 0o600)
        let store = DAVStore(root: root)
        let upload = try await store.beginUpload("secret.md")
        try await store.append(upload, Data("new".utf8), limit: 100)
        let temporary = try #require(names(root).first { $0.hasPrefix(DAVStore.temporaryPrefix) })
        func mode(_ name: String) -> Int {
            let value = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(name).path)
            return (value?[.posixPermissions] as? Int) ?? -1
        }
        #expect(mode(temporary) == 0o600)
        _ = try await store.commit(upload, condition: .none)
        #expect(mode("secret.md") == 0o600 && text(root, "secret.md") == "new")
        // A new file gets the usual permissions of the process, not more.
        let fresh = try await store.beginUpload("fresh.md")
        _ = try await store.commit(fresh, condition: .none)
        #expect(mode("fresh.md") == DAVStore.newFileMode)
    }

    @Test func aNoteOfAFolderThatCouldNotBePutBackSurvivesUntilItIs() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, DAVStore.asidePrefix + "x/kept.md", "kept")
        try Data("Old".utf8).write(
            to: root.appendingPathComponent(DAVStore.asidePrefix + "x" + DAVStore.asideNoteSuffix))
        let logged = Counter()
        DAVStore(root: root, renamer: { _, _ in -1 }, log: { logged.add($0) }).removeOrphanedTemporaryFiles()
        #expect(logged.log.contains("Old"))
        #expect(names(root).contains(DAVStore.asidePrefix + "x" + DAVStore.asideNoteSuffix))
        // The next start has working renames and finds the note.
        DAVStore(root: root).removeOrphanedTemporaryFiles()
        #expect(text(root, "Old/kept.md") == "kept")
        #expect(names(root) == ["Old"])
    }
}

struct DAVStoreRoundThreeTests {
    @Test func theNameOfTheExtensionsIsNotListedAtTheRoot() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, DAVStore.reservedName + "/x.md", "x")
        try put(root, "Folder/" + DAVStore.reservedName + "/y.md", "y")
        try put(root, "a.md", "a")
        let store = DAVStore(root: root, excludedFolders: ["Private"])
        try put(root, "Private/p.md", "p")
        // What `lookup` refuses is not listed, and what is listed can be looked up.
        let listed = try await store.children(of: "").map(\.path)
        #expect(listed == ["Folder", "a.md"])
        for path in listed { #expect(try await store.lookup(path) != nil) }
        for refused in [DAVStore.reservedName, "Private", ".note62", DAVStore.temporaryPrefix + "x"] {
            #expect(!listed.contains(refused))
            _ = try? await store.lookup(refused).map { _ in Issue.record("\(refused) can be looked up") }
        }
        // Deeper down the name is an ordinary one.
        #expect(try await store.children(of: "Folder").map(\.path) == ["Folder/" + DAVStore.reservedName])
    }

    @Test func twoHardLinksAreTwoItems() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, "a.md", "same")
        try FileManager.default.linkItem(
            at: root.appendingPathComponent("a.md"), to: root.appendingPathComponent("b.md"))
        let store = DAVStore(root: root)
        // Without Overwrite the existing target is a conflict of versions, and nothing is touched.
        await #expect(throws: DAVStore.Failure.preconditionFailed) {
            _ = try await store.move(from: "a.md", to: "b.md", overwrite: false)
        }
        #expect(names(root) == ["a.md", "b.md"])
        // With it the move leaves one name.
        let created = try await store.move(from: "a.md", to: "b.md", overwrite: true)
        #expect(!created && names(root) == ["b.md"] && text(root, "b.md") == "same")
    }

    @Test func aStoppedMonitorNeverAnswersIncrementally() async throws {
        let log = ChangeLog()
        await log.record(["a.md"])
        let before = await log.cursor
        await log.stopMonitoring()
        #expect(await log.changes(since: before).reset)
        // A cursor given out after the stop gets a reset too: the files are no longer followed.
        let after = await log.cursor
        await log.record(["b.md"])
        #expect(await log.changes(since: after).reset)
        #expect(await log.changes(since: nil).reset)
    }

    @Test func aMoveChecksTheConditionOnTheSource() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, "a.md", "x")
        let store = DAVStore(root: root)
        let etag = try #require(try await store.lookup("a.md")?.etag)
        await #expect(throws: DAVStore.Failure.preconditionFailed) {
            _ = try await store.move(from: "a.md", to: "b.md", overwrite: true, condition: .matches(["\"stale\""]))
        }
        #expect(names(root) == ["a.md"])
        _ = try await store.move(from: "a.md", to: "b.md", overwrite: true, condition: .matches([etag]))
        #expect(names(root) == ["b.md"])
    }

    @Test func aRenameThatOnlyChangesTheSpellingIsStillARename() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, "note.md", "x")
        let store = DAVStore(root: root)
        _ = try await store.move(from: "note.md", to: "Note.md", overwrite: false)
        #expect(names(root) == ["Note.md"])
    }

    /// Where the folder `Dir` can also be reached as `dir` (a Mac volume that ignores case): only there the
    /// same item can have two spellings in the path above it.
    private func caseInsensitive(_ root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("DIR").path)
    }

    @Test func aMoveToAnotherSpellingOfTheParentNeverDeletesTheOnlyFile() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try put(root, "Dir/x.md", "only copy")
        try put(root, "Dir/Sub/y.md", "folder content")
        guard caseInsensitive(root.appendingPathComponent("dir").deletingLastPathComponent()) else { return }
        let store = DAVStore(root: root)
        for (from, to) in [("Dir/x.md", "dir/x.md"), ("Dir/x.md", "dir/X.md"), ("Dir/x.md", "DIR/x.md")] {
            for overwrite in [true, false] {
                _ = try? await store.move(from: from, to: to, overwrite: overwrite)
                let present = names(root, "Dir").filter { $0.lowercased() == "x.md" }
                #expect(present.count == 1, "\(from) -> \(to) overwrite \(overwrite)")
                #expect(text(root, "Dir/" + present[0]) == "only copy")
            }
        }
        // The same for a folder.
        for overwrite in [true, false] {
            _ = try? await store.move(from: "Dir/Sub", to: "dir/sub", overwrite: overwrite)
            let present = names(root, "Dir").filter { $0.lowercased() == "sub" }
            #expect(present.count == 1)
            #expect(text(root, "Dir/" + present[0] + "/y.md") == "folder content")
        }
        // Parents spelled in another Unicode normalization.
        try put(root, "Café/z.md", "z")
        let decomposed = "Cafe\u{301}/z.md"
        _ = try? await store.move(from: "Café/z.md", to: decomposed, overwrite: true)
        #expect(text(root, "Café/z.md") == "z")
    }
}
