import Foundation
import Testing

@testable import VaultKit

@Suite struct TrashLedgerTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ days: Double) -> Date { Self.start.addingTimeInterval(days * 86400) }

    private func snapshotKeys(_ folder: TempFolder, _ field: String) throws -> [String] {
        let data = try folder.read(".trash/\(TrashLedger.fileName)")
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try #require(object[field] as? [String: Any])
        return items.keys.sorted()
    }

    private func logLines(_ folder: TempFolder) throws -> Int {
        let data = try folder.read(".trash/\(TrashLedger.logName)")
        return data.split(separator: UInt8(ascii: "\n")).count
    }

    // MARK: Time of the move

    @Test func aFolderOfOldNotesCountsFromTheMoveOnceTheTrashWasListed() throws {
        try withVault { vault, folder in
            try folder.write("Work/Deep/old.md", "old\n")
            try folder.write("Work/b.md", "b\n")
            let trashPath = try vault.moveToTrash("Work", at: at(0))
            #expect(trashPath == ".trash/Work")
            let first = try vault.listTrash(now: at(0))
            #expect(first.count == 2)
            #expect(first.allSatisfy { $0.trashedAt == at(0) })
            // Listed later, they keep the moment they were first seen at.
            let later = try vault.listTrash(now: at(40))
            #expect(later.allSatisfy { $0.trashedAt == at(0) })
        }
    }

    @Test func aLaterChangeInTheSameFolderDoesNotMoveTheTimeOfTheOthers() throws {
        try withVault { vault, folder in
            try folder.write("Notes/a.md", "a\n")
            try folder.write("Notes/b.md", "b\n")
            try vault.moveToTrash("Notes/a.md", at: at(0))
            try vault.moveToTrash("Notes/b.md", at: at(20))
            let first = try vault.listTrash(now: at(25))
            let entry = try #require(first.first { $0.path == ".trash/Notes/a.md" })
            let other = try #require(first.first { $0.path == ".trash/Notes/b.md" })
            try vault.deleteFromTrash(other)
            let after = try vault.listTrash(now: at(26))
            #expect(after.count == 1)
            #expect(after.first?.trashedAt == entry.trashedAt)
            #expect(entry.trashedAt == at(0))
        }
    }

    @Test func aFileThatCameIntoAnOldTrashedFolderLaterDoesNotInheritItsTime() throws {
        try withVault { vault, folder in
            try folder.write("Projekty/X/old.md", "old\n")
            try vault.moveToTrash("Projekty/X", at: at(0))
            _ = try vault.listTrash(now: at(0))
            // The folder is made again and a note of it is trashed into the old trashed folder.
            try folder.write("Projekty/X/new.md", "new\n")
            let path = try vault.moveToTrash("Projekty/X/new.md", at: at(29))
            #expect(path == ".trash/Projekty/X/new.md")
            let entries = try vault.listTrash(now: at(29.5))
            let new = try #require(entries.first { $0.path == path })
            let old = try #require(entries.first { $0.path == ".trash/Projekty/X/old.md" })
            #expect(new.trashedAt == at(29))
            #expect(old.trashedAt == at(0))
        }
    }

    @Test func aNoteThatCouldNotBeWrittenOnlyDelaysTheEmptying() throws {
        try withVault { vault, folder in
            try folder.write("Projekty/X/old.md", "old\n")
            try vault.moveToTrash("Projekty/X", at: at(0))
            _ = try vault.listTrash(now: at(0))
            // The log cannot be appended to: a folder sits where the file would be.
            try folder.mkdir(".trash/\(TrashLedger.logName)")
            try folder.write("Projekty/X/new.md", "new\n")
            let path = try vault.moveToTrash("Projekty/X/new.md", at: at(29))
            let entries = try vault.listTrash(now: at(29.5))
            let new = try #require(entries.first { $0.path == path })
            // No note of its own, so it is first seen when listed, not the day the folder went.
            #expect(new.trashedAt == at(29.5))
        }
    }

    @Test func aNoteInAnotherLetterCaseStillCoversTheItem() throws {
        try withVault { vault, folder in
            try folder.write(".trash/Notes/a.md", "a\n")
            var info = stat()
            #expect(stat(folder.path(".trash/Notes/a.md"), &info) == 0)
            vault.noteTrashed(".trash/NOTES/A.MD", at: at(5), identity: TrashLedger.Identity(info), locked: true)
            let entries = try vault.listTrash(now: at(100))
            #expect(entries.first?.trashedAt == at(5))
        }
    }

    @Test func whatHasNoNoteIsFirstSeenWhenListedAndKeepsThatMoment() throws {
        try withVault { vault, folder in
            try folder.write(".trash/old.md", "from an old trash\n")
            let first = try vault.listTrash(now: at(100))
            #expect(first.first?.trashedAt == at(100))
            let later = try vault.listTrash(now: at(110))
            #expect(later.first?.trashedAt == at(100))
        }
    }

    @Test func aDamagedLedgerIsAnEmptyOneAndNothingIsEmptiedSooner() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            try folder.write(".trash/\(TrashLedger.fileName)", "{ not json")
            try folder.write(".trash/\(TrashLedger.logName)", "garbage\n{\n")
            let entries = try vault.listTrash(now: at(50))
            #expect(entries.first?.trashedAt == at(50))
            let keys = try snapshotKeys(folder, "seen")
            #expect(keys == [".trash/a.md"])
        }
    }

    @Test func aLedgerOfANewerVersionIsNotTrustedAndNotOverwritten() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let newer = Data("{\"version\":2,\"moments\":{\".trash/a.md\":1}}".utf8)
            try folder.writeData(".trash/\(TrashLedger.fileName)", newer)
            let entries = try vault.listTrash(now: at(50))
            #expect(entries.first?.trashedAt == at(50))
            let again = try vault.listTrash(now: at(90))
            #expect(again.first?.trashedAt == at(90))
            let after = try folder.read(".trash/\(TrashLedger.fileName)")
            #expect(after == newer)
        }
    }

    @Test func recordsOfThingsThatAreGoneAreDropped() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try folder.write("b.md", "b\n")
            try vault.moveToTrash("a.md", at: at(0))
            try vault.moveToTrash("b.md", at: at(1))
            _ = try vault.listTrash(now: at(2))
            try vault.restoreFromTrash(".trash/a.md", to: "a.md")
            _ = try vault.listTrash(now: at(3))
            let moved = try snapshotKeys(folder, "moved")
            let seen = try snapshotKeys(folder, "seen")
            #expect(moved == [".trash/b.md"])
            #expect(seen == [".trash/b.md"])
            #expect(!folder.exists(".trash/\(TrashLedger.logName)"))
        }
    }

    @Test func theLedgerIsNeitherListedNorRestorable() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let entries = try vault.listTrash(now: at(1))
            #expect(entries.map(\.path) == [".trash/a.md"])
            for name in [TrashLedger.fileName, TrashLedger.logName] {
                #expect(throws: VaultError.invalidPath(".trash/\(name)")) {
                    try vault.restoreFromTrash(".trash/\(name)", to: "x.json")
                }
            }
        }
    }

    @Test func aFileWithTheNameOfTheLedgerGetsAnotherNameInTheTrash() throws {
        try withVault { vault, folder in
            try folder.write(TrashLedger.fileName, "mine\n")
            try folder.write(TrashLedger.logName, "mine too\n")
            let first = try vault.moveToTrash(TrashLedger.fileName, at: at(0))
            let second = try vault.moveToTrash(TrashLedger.logName, at: at(0))
            #expect(first == ".trash/.trash-times 2.json")
            #expect(second == ".trash/.trash-times 2.log")
            let entries = try vault.listTrash(now: at(1))
            #expect(entries.count == 2)
            let kept = try folder.read(first)
            #expect(kept == Data("mine\n".utf8))
        }
    }

    // MARK: Many files

    @Test func trashingManyFilesAppendsAndNeverRewritesTheSnapshot() throws {
        try withVault { vault, folder in
            let count = 300
            for index in 0..<count {
                try folder.write("Bulk/f\(index).md", "n\(index)\n")
                try vault.moveToTrash("Bulk/f\(index).md", at: at(Double(index) / 100))
            }
            // One line each; there is no snapshot until the trash is listed.
            let lines = try logLines(folder)
            #expect(lines == count)
            #expect(!folder.exists(".trash/\(TrashLedger.fileName)"))
            let entries = try vault.listTrash(now: at(10))
            #expect(entries.count == count)
            #expect(folder.exists(".trash/\(TrashLedger.fileName)"))
            #expect(!folder.exists(".trash/\(TrashLedger.logName)"))
            // Emptying them all reads the ledger once and deletes every one.
            let result = vault.deleteFromTrash(entries)
            #expect(result.deleted == count)
            #expect(result.ledgerReads == 1)
            #expect(result.failure == nil)
            #expect(!folder.exists(".trash/Bulk"))
        }
    }

    @Test func trashingWhileTheEmptyFoldersAreBeingRemovedNeverFails() throws {
        try withVault { vault, folder in
            let count = 60
            for index in 0..<count { try folder.write("Notes/f\(index).md", "n\n") }
            let failures = Counter()
            DispatchQueue.concurrentPerform(iterations: count + 20) { index in
                if index < count {
                    do { try vault.moveToTrash("Notes/f\(index).md", at: at(1)) } catch { failures.increment() }
                } else {
                    vault.removeEmptyTrashFolders()
                }
            }
            #expect(failures.value == 0)
            let entries = try vault.listTrash(now: at(2))
            #expect(entries.count == count)
        }
    }

    @Test func aFileTrashedWhileTheTrashIsListedNeverGetsTheOldTimeOfItsFolder() throws {
        try withVault { vault, folder in
            try folder.write("X/old.md", "old\n")
            try vault.moveToTrash("X", at: at(0))
            _ = try vault.listTrash(now: at(0))
            let count = 40
            for index in 0..<count { try folder.write("X/n\(index).md", "n\n") }
            let tooOld = Counter()
            DispatchQueue.concurrentPerform(iterations: count * 2) { index in
                if index < count {
                    _ = try? vault.moveToTrash("X/n\(index).md", at: at(29))
                } else if let entries = try? vault.listTrash(now: at(29)) {
                    for entry in entries where entry.path.contains("/n") && entry.trashedAt < at(29) {
                        tooOld.increment()
                    }
                }
            }
            #expect(tooOld.value == 0)
            let entries = try vault.listTrash(now: at(29))
            let fresh = entries.filter { $0.path.contains("/n") }
            #expect(fresh.count == count)
            #expect(fresh.allSatisfy { $0.trashedAt == at(29) })
        }
    }

    // MARK: Deleting what was listed

    @Test func aReplacedItemIsNotDeleted() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "short\n")
            try vault.moveToTrash("a.md", at: at(0))
            let listed = try #require(try vault.listTrash(now: at(1)).first)
            // Restored, and another file went to the trash under the same name.
            try vault.restoreFromTrash(listed.path, to: "a.md")
            try folder.write("a.md", "a different, longer content\n")
            try vault.moveToTrash("a.md", at: at(2))
            let deleted = try vault.deleteFromTrash(listed)
            #expect(!deleted)
            #expect(folder.exists(".trash/a.md"))
        }
    }

    @Test func anItemWhoseRecordChangedIsNotDeleted() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let listed = try #require(try vault.listTrash(now: at(1)).first)
            var ledger = vault.loadTrashLedger()
            let identity = try #require(ledger.moved[".trash/a.md"]?.identity)
            ledger.note(".trash/a.md", at: at(30).timeIntervalSince1970, identity: identity)
            try vault.storeTrashLedger(ledger)
            let deleted = try vault.deleteFromTrash(listed)
            #expect(!deleted)
            #expect(folder.exists(".trash/a.md"))
        }
    }

    @Test func aListedItemIsDeletedAndAGoneOneIsSkipped() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let listed = try #require(try vault.listTrash(now: at(1)).first)
            let first = try vault.deleteFromTrash(listed)
            let second = try vault.deleteFromTrash(listed)
            #expect(first)
            #expect(!second)
            #expect(!folder.exists(".trash/a.md"))
        }
    }

    // MARK: Links

    @Test func aLinkInTheTrashIsListedAndRemovedButNeverFollowed() throws {
        try withVault { vault, folder in
            let outside = try TempFolder("outside")
            defer { outside.cleanup() }
            try outside.write("precious.md", "keep\n")
            try folder.mkdir(".trash")
            try folder.symlink(".trash/Link", to: outside.url.path)
            let entries = try vault.listTrash(now: at(0))
            #expect(entries.map(\.kind) == [.link])
            let removed = try vault.deleteFromTrash(try #require(entries.first))
            #expect(removed)
            #expect(!FileManager.default.fileExists(atPath: folder.path(".trash/Link")))
            #expect(outside.exists("precious.md"))
        }
    }

    @Test func aFolderSwappedForALinkAfterTheListingIsRefused() throws {
        try withVault { vault, folder in
            let outside = try TempFolder("outside")
            defer { outside.cleanup() }
            try outside.write("a.md", "outside\n")
            try folder.write("Work/a.md", "a\n")
            try vault.moveToTrash("Work", at: at(0))
            let listed = try #require(try vault.listTrash(now: at(1)).first)
            try FileManager.default.removeItem(atPath: folder.path(".trash/Work"))
            try folder.symlink(".trash/Work", to: outside.url.path)
            let deleted = try vault.deleteFromTrash(listed)
            #expect(!deleted)
            #expect(outside.exists("a.md"))
        }
    }

    @Test func aTrashThatIsALinkIsNotWalked() throws {
        try withVault { vault, folder in
            let outside = try TempFolder("outside")
            defer { outside.cleanup() }
            try outside.write("a.md", "outside\n")
            try folder.symlink(".trash", to: outside.url.path)
            #expect(throws: VaultError.self) { try vault.listTrash(now: at(0)) }
            vault.removeEmptyTrashFolders()
            #expect(outside.exists("a.md"))
        }
    }

    // MARK: Empty folders

    @Test func onlyEmptyFoldersAreRemovedAndNeverRecursively() throws {
        try withVault { vault, folder in
            let outside = try TempFolder("outside")
            defer { outside.cleanup() }
            try outside.write("keep.md", "keep\n")
            try folder.mkdir(".trash/Empty/Nested")
            try folder.write(".trash/Full/a.md", "a\n")
            try folder.mkdir(".trash/Full/Inner")
            try folder.symlink(".trash/Linked", to: outside.url.path)
            vault.removeEmptyTrashFolders()
            #expect(!folder.exists(".trash/Empty"))
            #expect(folder.exists(".trash/Full/a.md"))
            #expect(!folder.exists(".trash/Full/Inner"))
            #expect(outside.exists("keep.md"))
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() { lock.withLock { count += 1 } }

    var value: Int { lock.withLock { count } }
}
