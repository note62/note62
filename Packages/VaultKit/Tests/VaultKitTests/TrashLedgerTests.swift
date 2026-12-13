import Foundation
import Testing

@testable import VaultKit

@Suite struct TrashLedgerTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ days: Double) -> Date { Self.start.addingTimeInterval(days * 86400) }

    private func ledgerKeys(_ folder: TempFolder) throws -> [String] {
        let data = try folder.read(".trash/\(TrashLedger.fileName)")
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try #require(object["items"] as? [String: Double])
        return items.keys.sorted()
    }

    // MARK: Time of the move

    @Test func theMoveIsNotedAndTheNotesOfAFolderShareIt() throws {
        try withVault { vault, folder in
            try folder.write("Work/Deep/old.md", "old\n")
            try folder.write("Work/b.md", "b\n")
            let trashPath = try vault.moveToTrash("Work", at: at(0))
            #expect(trashPath == ".trash/Work")
            // Notes that nobody touched for a year are not older than the move.
            let entries = try vault.listTrash(now: at(40))
            #expect(entries.count == 2)
            #expect(entries.allSatisfy { $0.trashedAt == at(0) })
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
            try vault.deleteFromTrash(try #require(first.first { $0.path == ".trash/Notes/b.md" }))
            let after = try vault.listTrash(now: at(26))
            #expect(after.count == 1)
            #expect(after.first?.trashedAt == entry.trashedAt)
            #expect(entry.trashedAt == at(0))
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
            let entries = try vault.listTrash(now: at(50))
            #expect(entries.first?.trashedAt == at(50))
            // It was written again, readable now.
            let keys = try ledgerKeys(folder)
            #expect(keys == [".trash/a.md"])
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
            let keys = try ledgerKeys(folder)
            #expect(keys == [".trash/b.md"])
        }
    }

    @Test func theLedgerIsNeitherListedNorRestorable() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try vault.moveToTrash("a.md", at: at(0))
            let entries = try vault.listTrash(now: at(1))
            #expect(entries.map(\.path) == [".trash/a.md"])
            #expect(throws: VaultError.invalidPath(".trash/\(TrashLedger.fileName)")) {
                try vault.restoreFromTrash(".trash/\(TrashLedger.fileName)", to: "x.json")
            }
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
            _ = try vault.updateTrashLedger { $0.set(".trash/a.md", to: at(30).timeIntervalSince1970) }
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
