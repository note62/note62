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

    /// Holds the lock of the trash on another thread until `release` is signalled.
    private final class LockHolder: @unchecked Sendable {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)

        func hold(_ path: String) {
            DispatchQueue.global().async {
                try? AtomicFile.withLock(at: path) {
                    self.started.signal()
                    self.release.wait()
                }
                self.finished.signal()
            }
        }
    }

    @Test func aRestoreWaitsForTheLockOfTheTrashAndTheItemStaysUntilThen() throws {
        try withVault { vault, folder in
            try folder.write("Dir/a.md", "a\n")
            try vault.moveToTrash("Dir", at: at(0))
            let lockPath = vault.trashLedgerLockPath
            AtomicFile.flockHook.count(prefix: lockPath)
            let holder = LockHolder()
            holder.hold(lockPath)
            holder.started.wait()
            let restored = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                try? vault.restoreFromTrash(".trash/Dir", to: "Dir")
                restored.signal()
            }
            // The restore has tried the lock more than once (the holder took it with the first call): it is
            // waiting, and nothing has been renamed.
            var waited = 0
            while AtomicFile.flockHook.calls(below: lockPath) < 3 && waited < 400 {
                Thread.sleep(forTimeInterval: 0.025)
                waited += 1
            }
            #expect(AtomicFile.flockHook.calls(below: lockPath) >= 3)
            #expect(folder.exists(".trash/Dir/a.md"))
            #expect(!folder.exists("Dir"))
            holder.release.signal()
            restored.wait()
            holder.finished.wait()
            #expect(folder.exists("Dir/a.md"))
            #expect(!folder.exists(".trash/Dir"))
            #expect(vault.loadTrashLedger().moved.isEmpty)
        }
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
}
