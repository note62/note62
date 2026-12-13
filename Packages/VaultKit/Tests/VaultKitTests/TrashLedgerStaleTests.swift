import Foundation
import Testing

@testable import VaultKit

/// A record is only as good as what lies at its path now, and a decision is only as good as the log it was made
/// on. None of this depends on real time, on file permissions or on whether the file system tells letters' case.
@Suite struct TrashLedgerStaleTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ days: Double) -> Date { Self.start.addingTimeInterval(days * 86400) }

    private func identity(_ folder: TempFolder, _ relative: String) throws -> TrashLedger.Identity {
        var info = stat()
        #expect(stat(folder.path(relative), &info) == 0)
        return TrashLedger.Identity(info)
    }

    // MARK: Items that fold to one path

    @Test func theIdentityOfAGroupIsNeitherOfItsMembersAndDoesNotDependOnTheirOrder() {
        let first = TrashLedger.Identity(device: 1, inode: 10, stamp: 100)
        let second = TrashLedger.Identity(device: 1, inode: 20, stamp: 200)
        #expect(first.combined(with: second) == second.combined(with: first))
        #expect(first.combined(with: second) != first)
        #expect(first.combined(with: second) != second)
    }

    @Test func aRecordMadeForOneItemDoesNotCountForAGroupThatFoldsToItsPath() {
        let first = TrashLedger.Identity(device: 1, inode: 10, stamp: 100)
        let second = TrashLedger.Identity(device: 1, inode: 20, stamp: 200)
        var ledger = TrashLedger()
        ledger.note(".trash/a.md", at: 1000, identity: first)
        #expect(ledger.time(for: ".trash/a.md", live: [".trash/a.md": first]) == 1000)
        #expect(ledger.time(for: ".trash/a.md", live: [".trash/a.md": first.combined(with: second)]) == nil)
        ledger.dropRecords(notMatching: [".trash/a.md": first.combined(with: second)])
        #expect(ledger.moved.isEmpty)
        #expect(ledger.seen.isEmpty)
    }

    /// Only where `a.md` and `A.md` are two files (Linux); elsewhere there is nothing to collide.
    @Test func aSecondItemThatFoldsToTheSamePathDoesNotInheritTheOlderMoment() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "first\n")
            try vault.moveToTrash("a.md", at: at(0))
            _ = try vault.listTrash(now: at(1))
            try folder.write(".trash/A.md", "second\n")
            guard folder.exists(".trash/a.md"), folder.exists(".trash/A.md"),
                try folder.read(".trash/a.md") != folder.read(".trash/A.md")
            else { return }
            let entries = try vault.listTrash(now: at(40))
            #expect(entries.count == 2)
            #expect(entries.allSatisfy { $0.trashedAt == at(40) })
        }
    }

    // MARK: A ledger that could not be written

    @Test func anItemWhoseSnapshotCouldNotBeWrittenIsDeletedByItsIdentityWhenTheUserAsked() throws {
        try withVault { vault, folder in
            // A folder where the snapshot belongs: it can be neither read nor replaced.
            try folder.mkdir(".trash/\(TrashLedger.fileName)")
            try folder.write(".trash/a.md", "a\n")
            let listed = try #require(try vault.listTrash(now: at(5)).first)
            #expect(listed.trashedAt == at(5))
            // By age it needs a record, which does not exist: nothing is deleted.
            let byAge = try vault.deleteFromTrash(listed, requireRecord: true)
            #expect(!byAge)
            #expect(folder.exists(".trash/a.md"))
            // Confirmed by the user, it is deleted by the identity of what was listed.
            let confirmed = try vault.deleteFromTrash(listed, requireRecord: false)
            #expect(confirmed)
            #expect(!folder.exists(".trash/a.md"))
        }
    }

    @Test func aConfirmedDeletionStillRefusesWhatTheLedgerSaysIsAnotherMoment() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let listed = try #require(try vault.listTrash(now: at(1)).first)
            var ledger = vault.loadTrashLedger()
            let same = try identity(folder, ".trash/a.md")
            ledger.note(".trash/a.md", at: at(30).timeIntervalSince1970, identity: same)
            try vault.storeTrashLedger(ledger)
            let deleted = try vault.deleteFromTrash(listed, requireRecord: false)
            #expect(!deleted)
            #expect(folder.exists(".trash/a.md"))
        }
    }

    // MARK: A ledger that changes during a batch

    @Test func anItemTrashedAgainDuringABatchIsNotDeletedOnTheOldRecord() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let entries = try vault.listTrash(now: at(1))
            #expect(entries.count == 1)
            // What a restore and a new trashing of the unchanged file leave behind (the same device, inode, kind
            // and size), appended by a move that did not wait for the lock, after the batch read the ledger.
            let same = try identity(folder, ".trash/a.md")
            var calls = 0
            let result = vault.deleteFromTrash(entries, requireRecord: true) {
                calls += 1
                if calls == 2 {
                    vault.noteTrashed(".trash/a.md", at: at(40), identity: same, locked: false)
                }
                return true
            }
            #expect(result.deleted == 0)
            #expect(result.ledgerReads == 2)
            #expect(folder.exists(".trash/a.md"))
        }
    }

    @Test func theLogIsKeptWhenSomethingWasAppendedAfterItWasRead() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let ledger = vault.loadTrashLedger()
            let same = try identity(folder, ".trash/a.md")
            vault.noteTrashed(".trash/a.md", at: at(40), identity: same, locked: false)
            try vault.storeTrashLedger(ledger)
            #expect(folder.exists(".trash/\(TrashLedger.logName)"))
            #expect(vault.loadTrashLedger().time(for: ".trash/a.md") == at(40).timeIntervalSince1970)
            // Folded again with nothing appended meanwhile, the log goes.
            try vault.storeTrashLedger(vault.loadTrashLedger())
            #expect(!folder.exists(".trash/\(TrashLedger.logName)"))
        }
    }

    // MARK: Restoring while the trash is being emptied

    /// Holds the lock of the trash on a thread of its own (never on one of the pool of Swift Concurrency or of
    /// Dispatch, which a blocked test could starve) until `release` is signalled. Every wait is bounded, so a
    /// failure is a failed test, not a hang.
    private final class LockHolder: @unchecked Sendable {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)

        func hold(_ path: String) {
            Thread.detachNewThread {
                try? AtomicFile.withLock(at: path) {
                    self.started.signal()
                    _ = self.release.wait(timeout: .now() + 60)
                }
                self.finished.signal()
            }
        }
    }

    /// Runs `body` on a thread of its own and waits for it without blocking a thread of the pool.
    private func onOwnThread<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { continuation.resume(with: Result { try body() }) }
        }
    }

    /// Waits (bounded) until `calls` calls of `flock` below the lock were made; true when they were.
    private static func waitForLockCalls(_ calls: Int, below path: String) -> Bool {
        var waited = 0
        while AtomicFile.flockHook.calls(below: path) < calls && waited < 2400 {
            Thread.sleep(forTimeInterval: 0.025)
            waited += 1
        }
        return AtomicFile.flockHook.calls(below: path) >= calls
    }

    private struct Held: Sendable {
        var holderStarted = false
        var restoreWaiting = false
        var inTrashWhileHeld = false
        var liveWhileHeld = false
        var restoreFinished = false
        var outcome: VaultError?
        var liveFileAfter = false
        var backFileAfter = false
        var trashFolderAfter = false
        var recordsAfter = 0
    }

    @Test func aRestoreWaitsForTheLockOfTheTrashAndTheItemStaysUntilThen() async throws {
        let seen = try await onOwnThread {
            var held = Held()
            try withVault { vault, folder in
                try folder.write("Dir/a.md", "a\n")
                try vault.moveToTrash("Dir", at: self.at(0))
                let lockPath = vault.trashLedgerLockPath
                AtomicFile.flockHook.count(prefix: lockPath)
                let holder = LockHolder()
                holder.hold(lockPath)
                held.holderStarted = holder.started.wait(timeout: .now() + 60) == .success
                let restored = DispatchSemaphore(value: 0)
                Thread.detachNewThread {
                    try? vault.restoreFromTrash(".trash/Dir", to: "Dir")
                    restored.signal()
                }
                // The restore has tried the lock more than once (the holder took it with the first call): it is
                // waiting, and nothing has been renamed.
                held.restoreWaiting = Self.waitForLockCalls(3, below: lockPath)
                held.inTrashWhileHeld = folder.exists(".trash/Dir/a.md")
                held.liveWhileHeld = folder.exists("Dir")
                holder.release.signal()
                held.restoreFinished = restored.wait(timeout: .now() + 60) == .success
                _ = holder.finished.wait(timeout: .now() + 60)
                held.liveFileAfter = folder.exists("Dir/a.md")
                held.trashFolderAfter = folder.exists(".trash/Dir")
                held.recordsAfter = vault.loadTrashLedger().moved.count
            }
            return held
        }
        #expect(seen.holderStarted)
        #expect(seen.restoreWaiting)
        #expect(seen.inTrashWhileHeld)
        #expect(!seen.liveWhileHeld)
        #expect(seen.restoreFinished)
        #expect(seen.liveFileAfter)
        #expect(!seen.trashFolderAfter)
        #expect(seen.recordsAfter == 0)
    }

    // MARK: Many entries in one folder

    @Test func emptyingManyEntriesOfOneFolderListsEachFolderOncePerChunk() throws {
        try withVault { vault, folder in
            for index in 0..<120 {
                try folder.write("Bulk/f\(index).md", "n\(index)\n")
            }
            try vault.moveToTrash("Bulk", at: at(0))
            let entries = try vault.listTrash(now: at(1))
            #expect(entries.count == 120)
            let result = vault.deleteFromTrash(entries, chunkSize: 1000)
            #expect(result.deleted == 120)
            // The root of the trash and the folder: two listings, not one per entry.
            #expect(result.directoryReads == 2)
            #expect(!folder.exists(".trash/Bulk"))
        }
    }

    // MARK: One grouping for the listing and the deletion

    @Test func pathsThatFoldToOneKeyAreOneGroupWhateverTheSpelling() throws {
        try withVault { _, folder in
            try folder.write("one.md", "1\n")
            try folder.write("two.md", "22\n")
            var first = stat()
            var second = stat()
            #expect(stat(folder.path("one.md"), &first) == 0)
            #expect(stat(folder.path("two.md"), &second) == 0)
            var identities: [String: TrashLedger.Identity] = [:]
            Vault.addIdentity(of: first, at: ".trash/Dir/a.md", to: &identities)
            Vault.addIdentity(of: second, at: ".trash/dir/A.MD", to: &identities)
            #expect(identities.count == 1)
            let expected = TrashLedger.Identity(first).combined(with: TrashLedger.Identity(second))
            #expect(identities[VaultPath.folded(".trash/dir/a.md")] == expected)
        }
    }

    /// With `Dir` and `dir` as two folders (a file system that tells letters' case) the entries of both are one group
    /// each; where they are one folder the case is plain. Either way what was listed can be emptied by age.
    @Test func entriesInFoldersThatFoldToOnePathAreDeletedOnTheirListedRecords() throws {
        try withVault { vault, folder in
            try folder.write(".trash/Dir/a.md", "upper\n")
            try folder.write(".trash/dir/a.md", "lower\n")
            let entries = try vault.listTrash(now: at(1))
            #expect(!entries.isEmpty)
            let result = vault.deleteFromTrash(entries, requireRecord: true)
            #expect(result.failure == nil)
            #expect(result.deleted == entries.count)
            #expect(!folder.exists(".trash/Dir/a.md"))
            #expect(!folder.exists(".trash/dir/a.md"))
        }
    }

    /// Where `a.md` and `A.md` are two files (Linux); on a system that folds them there is only one.
    @Test func twoFilesOfOneFolderThatFoldToOneKeyAreBothDeletedOnTheirListedRecord() throws {
        try withVault { vault, folder in
            try folder.write(".trash/a.md", "lower\n")
            try folder.write(".trash/A.md", "upper\n")
            let entries = try vault.listTrash(now: at(1))
            let result = vault.deleteFromTrash(entries, requireRecord: true)
            #expect(result.failure == nil)
            #expect(result.deleted == entries.count)
            #expect(try vault.listTrash(now: at(2)).isEmpty)
        }
    }

    // MARK: Locks first

    @Test func aRestoreThatWaitedForTheLockDoesNotUseWhatItFoundBeforeIt() async throws {
        let seen = try await onOwnThread {
            var held = Held()
            try withVault { vault, folder in
                try folder.write("Dir/a.md", "a\n")
                try vault.moveToTrash("Dir", at: self.at(0))
                let lockPath = vault.trashLedgerLockPath
                AtomicFile.flockHook.count(prefix: lockPath)
                let holder = LockHolder()
                holder.hold(lockPath)
                held.holderStarted = holder.started.wait(timeout: .now() + 60) == .success
                // The restore of a file in the folder waits for the lock...
                let finished = DispatchSemaphore(value: 0)
                let outcome = Box<VaultError?>(nil)
                Thread.detachNewThread {
                    do {
                        try vault.restoreFromTrash(".trash/Dir/a.md", to: "Back/a.md")
                    } catch let error as VaultError {
                        outcome.value = error
                    } catch {}
                    finished.signal()
                }
                held.restoreWaiting = Self.waitForLockCalls(3, below: lockPath)
                // ...while the folder goes back to the vault (what the other restore does).
                try FileManager.default.moveItem(atPath: folder.path(".trash/Dir"), toPath: folder.path("Dir"))
                holder.release.signal()
                held.restoreFinished = finished.wait(timeout: .now() + 60) == .success
                _ = holder.finished.wait(timeout: .now() + 60)
                held.outcome = outcome.value
                held.liveFileAfter = folder.exists("Dir/a.md")
                held.backFileAfter = folder.exists("Back/a.md")
            }
            return held
        }
        #expect(seen.holderStarted)
        #expect(seen.restoreWaiting)
        #expect(seen.restoreFinished)
        // The file was looked for in the trash after the lock, so it was not found, and the live folder is
        // untouched.
        #expect(seen.outcome == .notFound(".trash/Dir/a.md"))
        #expect(seen.liveFileAfter)
        #expect(!seen.backFileAfter)
    }

    // MARK: Replaying forgettings

    @Test func replayingManyForgettingsVisitsEachKeyOnce() {
        let count = 2000
        var log = Data()
        let identity = TrashLedger.Identity(device: 1, inode: 1, stamp: 1)
        for index in 0..<count {
            log.append(TrashLedger.logLine(for: ".trash/d/f\(index).md", at: 5, identity: identity))
        }
        for index in 0..<count { log.append(TrashLedger.forgetLine(for: ".trash/d/f\(index).md")) }
        let single = TrashLedger(snapshot: nil, log: log)
        #expect(single.moved.isEmpty)
        #expect(single.seen.isEmpty)
        // One visit per forgetting, not one pass over all the records for each.
        #expect(single.forgetVisits <= 2 * count)

        var folderLog = Data()
        for index in 0..<count {
            folderLog.append(TrashLedger.logLine(for: ".trash/d/f\(index).md", at: 5, identity: identity))
        }
        folderLog.append(TrashLedger.forgetLine(for: ".trash/d"))
        let whole = TrashLedger(snapshot: nil, log: folderLog)
        #expect(whole.moved.isEmpty)
        #expect(whole.forgetVisits <= count + 1)
    }
    // MARK: Groups across chunks

    private func entry(_ path: String) -> TrashEntry {
        TrashEntry(path: path, kind: .file, size: 1, device: 1, inode: 1, trashedAt: at(0))
    }

    @Test func entriesWhosePathsFoldToOneKeyAreNeverSplitBetweenChunks() {
        let entries =
            [entry(".trash/Dir/a.md")] + (0..<5).map { entry(".trash/x/f\($0).md") } + [entry(".trash/dir/a.md")]
        let chunks = Vault.chunks(of: entries, size: 2)
        #expect(chunks.flatMap { $0 }.count == entries.count)
        let holding = chunks.filter { chunk in chunk.contains { VaultPath.folded($0.path) == ".trash/dir/a.md" } }
        #expect(holding.count == 1)
        #expect(holding.first?.count == 2 || (holding.first?.count ?? 0) > 2)
        let held = Set(holding.first?.map(\.path) ?? [])
        #expect(held.isSuperset(of: [".trash/Dir/a.md", ".trash/dir/a.md"]))
    }

    @Test func aGroupThatSpansTheChunkSizeIsStillDeletedAsAWhole() throws {
        try withVault { vault, folder in
            try folder.write(".trash/Dir/a.md", "upper\n")
            try folder.write(".trash/dir/a.md", "lower\n")
            for index in 0..<5 { try folder.write(".trash/x/f\(index).md", "n\(index)\n") }
            let entries = try vault.listTrash(now: at(1))
            let result = vault.deleteFromTrash(entries, chunkSize: 2, requireRecord: true)
            #expect(result.failure == nil)
            #expect(result.deleted == entries.count)
            #expect(try vault.listTrash(now: at(2)).isEmpty)
        }
    }

    // MARK: Paths by components, not by characters

    @Test func aFolderNameThatStartsWithACombiningMarkIsFoundByItsComponents() {
        // `/` and the mark that follows it are one `Character`; the keys must still split at the slash.
        let key = ".trash/\u{301}dir/a.md"
        #expect(TrashLedger.parentKey(of: key) == ".trash/\u{301}dir")
        #expect(TrashLedger.parentKey(of: ".trash/\u{301}dir") == ".trash")
        #expect(TrashLedger.key(key, isBelow: ".trash/\u{301}dir"))
        var ledger = TrashLedger()
        let identity = TrashLedger.Identity(device: 1, inode: 1, stamp: 0)
        ledger.note(".trash/\u{301}dir", at: 7, identity: identity)
        #expect(ledger.time(for: key) == 7)
        ledger.note(key, at: 9, identity: identity)
        ledger.forget(".trash/\u{301}dir")
        #expect(ledger.moved.isEmpty)
        #expect(ledger.seen.isEmpty)
        #expect(TrashLedger.withAncestors(of: [key]).contains(".trash"))
    }
}

private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
