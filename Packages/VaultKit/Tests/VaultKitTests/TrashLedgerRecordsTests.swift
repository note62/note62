import Foundation
import Testing

@testable import VaultKit

/// Identity of the records, forgetting, damaged log lines, the cap of the log and the lock that is not waited for.
@Suite struct TrashLedgerRecordsTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ days: Double) -> Date { Self.start.addingTimeInterval(days * 86400) }

    @Test func aLostForgetLineDoesNotMakeANewItemAtTheSamePathOld() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "old\n")
            try vault.moveToTrash("a.md", at: at(0))
            let listed = try #require(try vault.listTrash(now: at(1)).first)
            #expect(try vault.deleteFromTrash(listed))
            // The forget line (and with it the note of the next item) is lost.
            try? FileManager.default.removeItem(atPath: folder.path(".trash/\(TrashLedger.logName)"))
            try folder.write(".trash/a.md", "new, different content\n")
            let again = try vault.listTrash(now: at(40))
            #expect(again.map(\.path) == [".trash/a.md"])
            #expect(again.first?.trashedAt == at(40))
        }
    }

    @Test func deletingAndRestoringForgetTheRecords() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try folder.write("Dir/b.md", "b\n")
            try vault.moveToTrash("a.md", at: at(0))
            try vault.moveToTrash("Dir", at: at(0))
            let listed = try vault.listTrash(now: at(1))
            let first = try #require(listed.first { $0.path == ".trash/a.md" })
            #expect(try vault.deleteFromTrash(first))
            try vault.restoreFromTrash(".trash/Dir", to: "Dir")
            let ledger = vault.loadTrashLedger()
            #expect(ledger.moved.isEmpty)
            #expect(ledger.seen.isEmpty)
        }
    }

    @Test func forgettingIgnoresLetterCaseAndCoversTheSubtree() throws {
        try withVault { vault, folder in
            try folder.write("Dir/A.md", "a\n")
            try vault.moveToTrash("Dir", at: at(0))
            _ = try vault.listTrash(now: at(1))
            var ledger = vault.loadTrashLedger()
            #expect(!ledger.seen.isEmpty)
            ledger.forget(VaultPath.folded(".trash/DIR"))
            #expect(ledger.moved.isEmpty)
            #expect(ledger.seen.isEmpty)
        }
    }

    @Test func aTruncatedLogLineDoesNotSwallowTheNextOne() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try folder.write("c.md", "c\n")
            try vault.moveToTrash("a.md", at: at(0))
            let log = URL(fileURLWithPath: folder.path(".trash/\(TrashLedger.logName)"))
            let handle = try FileHandle(forWritingTo: log)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("\n{\"p\":\".trash/b.md\",\"t\":12".utf8))  // cut short, no newline
            try handle.close()
            try vault.moveToTrash("c.md", at: at(3))
            let times = Dictionary(
                uniqueKeysWithValues: try vault.listTrash(now: at(10)).map { ($0.path, $0.trashedAt) })
            #expect(times[".trash/a.md"] == at(0))
            #expect(times[".trash/c.md"] == at(3))
        }
    }

    @Test func aLogOverTheLimitIsFoldedIntoTheSnapshotByTheNextWriter() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try folder.write("b.md", "b\n")
            try vault.moveToTrash("a.md", at: at(0))
            var info = stat()
            #expect(stat(folder.path("b.md"), &info) == 0)
            try vault.moveToTrash("b.md", at: at(1))
            #expect(!folder.exists(".trash/\(TrashLedger.fileName)"))
            vault.noteTrashed(
                ".trash/b.md", at: at(1), identity: TrashLedger.Identity(info), locked: true, limit: 1)
            #expect(folder.exists(".trash/\(TrashLedger.fileName)"))
            #expect(!folder.exists(".trash/\(TrashLedger.logName)"))
            let times = Dictionary(
                uniqueKeysWithValues: try vault.listTrash(now: at(10)).map { ($0.path, $0.trashedAt) })
            #expect(times[".trash/a.md"] == at(0))
        }
    }

    @Test func movingToTheTrashDoesNotWaitForABusyLock() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            let lockPath = vault.trashLedgerLockPath
            AtomicFile.flockHook.count(prefix: lockPath)
            var target = ""
            try AtomicFile.withLock(at: lockPath) {
                target = try vault.moveToTrash("a.md", at: at(0))
            }
            let calls = AtomicFile.flockHook.calls(below: lockPath)
            #expect(target == ".trash/a.md")
            #expect(folder.exists(".trash/a.md"))
            // One call took the lock held by the test, the rest are the few tries of the move.
            #expect(calls <= 1 + Vault.briefLockAttempts + 1)
        }
    }

    @Test func aBigDeletionIsDoneInChunksThatReleaseTheLock() throws {
        try withVault { vault, folder in
            for index in 0..<25 {
                try folder.write("f\(index).md", "n\(index)\n")
                try vault.moveToTrash("f\(index).md", at: at(0))
            }
            let entries = try vault.listTrash(now: at(40))
            let result = vault.deleteFromTrash(entries, chunkSize: 10)
            #expect(result.deleted == 25)
            #expect(result.ledgerReads == 3)
            #expect(result.failure == nil)
        }
    }
}
