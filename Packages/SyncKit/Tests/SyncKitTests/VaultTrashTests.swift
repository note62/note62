import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct VaultTrashTests {
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ days: Double) -> Date { Self.start.addingTimeInterval(days * 86400) }

    private func withVault(_ body: (Vault, URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(try Vault.open(at: url), url)
    }

    private func exists(_ url: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }

    @Test func notesOfATrashedFolderAreEmptiedThirtyDaysAfterTheMoveNotTheirAge() throws {
        try withVault { vault, url in
            try vault.writeNote("a\n", to: "Work/Deep/a.md")
            try vault.writeNote("b\n", to: "Work/b.md")
            try vault.moveToTrash("Work", at: at(0))
            let trash = VaultTrash(vault: vault)
            // The notes inside are first seen when the trash is listed, which the app does right after the move.
            _ = try trash.items(now: at(0))
            let early = try trash.emptyExpired(now: at(29))
            #expect(early == 0)
            #expect(exists(url, ".trash/Work/Deep/a.md"))
            let late = try trash.emptyExpired(now: at(31))
            #expect(late == 2)
            let left = try trash.items(now: at(31))
            #expect(left.isEmpty)
            #expect(!exists(url, ".trash/Work"))
        }
    }

    @Test func aBusyFolderOfTheTrashDoesNotKeepOldFilesAlive() throws {
        try withVault { vault, url in
            try vault.writeNote("old\n", to: "Notes/old.md")
            try vault.moveToTrash("Notes/old.md", at: at(0))
            for day in stride(from: 5.0, through: 40.0, by: 5.0) {
                let name = "Notes/n\(Int(day)).md"
                try vault.writeNote("n\n", to: name)
                try vault.moveToTrash(name, at: at(day))
            }
            let trash = VaultTrash(vault: vault)
            let removed = try trash.emptyExpired(now: at(41))
            // Everything trashed on day 10 or earlier is over thirty days old; day 15 and later is not.
            #expect(removed == 3)
            #expect(!exists(url, ".trash/Notes/old.md"))
            #expect(exists(url, ".trash/Notes/n15.md"))
        }
    }

    @Test func aTrashWithoutNotesIsEmptiedThirtyDaysAfterItWasFirstSeen() throws {
        try withVault { vault, url in
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent(".trash"), withIntermediateDirectories: true)
            try Data("from an old trash\n".utf8).write(to: url.appendingPathComponent(".trash/old.md"))
            let trash = VaultTrash(vault: vault)
            let first = try trash.emptyExpired(now: at(1000))
            #expect(first == 0)
            let early = try trash.emptyExpired(now: at(1029))
            #expect(early == 0)
            let late = try trash.emptyExpired(now: at(1031))
            #expect(late == 1)
        }
    }

    @Test func emptyingTheTrashDeletesTheConfirmedListAndNothingElse() throws {
        try withVault { vault, url in
            try vault.writeNote("a\n", to: "Work/Deep/a.md")
            try vault.writeNote("b\n", to: "b.md")
            try vault.moveToTrash("Work", at: at(0))
            try vault.moveToTrash("b.md", at: at(0))
            let trash = VaultTrash(vault: vault)
            let confirmed = try trash.items(now: at(1))
            // Synchronization trashed another file after the question was asked.
            try vault.writeNote("late\n", to: "late.md")
            try vault.moveToTrash("late.md", at: at(1))
            let removed = try trash.emptyAll(confirmed)
            #expect(removed == 2)
            let left = try trash.items(now: at(2))
            #expect(left.map(\.originalPath) == ["late.md"])
            #expect(!exists(url, ".trash/Work"))
        }
    }

    @Test func linksAndOtherThingsAreEmptiedToo() throws {
        try withVault { vault, url in
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("out-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: outside) }
            try Data("keep\n".utf8).write(to: outside.appendingPathComponent("keep.md"))
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent(".trash"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: url.appendingPathComponent(".trash/Link"), withDestinationURL: outside)
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items(now: at(0))
            #expect(listed.count == 1)
            #expect(listed.first?.isFile == false)
            let removed = try trash.emptyAll(listed)
            #expect(removed == 1)
            let left = try trash.items(now: at(0))
            #expect(left.isEmpty)
            #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("keep.md").path))
        }
    }

    @Test func aLinkIsNotRestored() throws {
        try withVault { vault, url in
            try FileManager.default.createDirectory(
                at: url.appendingPathComponent(".trash"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: url.appendingPathComponent(".trash/Link"),
                withDestinationURL: FileManager.default.temporaryDirectory)
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items(now: at(0))
            let item = try #require(listed.first)
            #expect(throws: VaultError.invalidPath(".trash/Link")) { try trash.restore(item) }
        }
    }

    @Test func anItemThatChangedAfterTheListingIsSkipped() throws {
        try withVault { vault, url in
            try vault.writeNote("a\n", to: "a.md")
            try vault.moveToTrash("a.md", at: at(0))
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items(now: at(40))
            let item = try #require(listed.first)
            // Restored, and a new file of another size trashed under the same name.
            try trash.restore(item)
            try vault.writeNote("a new file with more in it\n", to: "a.md")
            try vault.moveToTrash("a.md", at: at(40))
            let removed = try trash.emptyExpired(now: at(41))
            #expect(removed == 0)
            #expect(exists(url, ".trash/a.md"))
            let deleted = try trash.deletePermanently(item)
            #expect(!deleted)
            #expect(exists(url, ".trash/a.md"))
        }
    }

    @Test func emptyingStopsWhenTheWindowIsClosed() throws {
        try withVault { vault, url in
            try vault.writeNote("a\n", to: "a.md")
            try vault.moveToTrash("a.md", at: at(0))
            let trash = VaultTrash(vault: vault)
            let removed = try trash.emptyExpired(now: at(40), shouldContinue: { false })
            #expect(removed == 0)
            #expect(exists(url, ".trash/a.md"))
        }
    }

    @Test func deletingOneFileKeepsTheOthers() throws {
        try withVault { vault, _ in
            try vault.writeNote("a\n", to: "a.md")
            try vault.writeNote("b\n", to: "b.md")
            try vault.moveToTrash("a.md", at: at(0))
            try vault.moveToTrash("b.md", at: at(0))
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items(now: at(1))
            let doomed = try #require(listed.first { $0.originalPath == "a.md" })
            let deleted = try trash.deletePermanently(doomed)
            #expect(deleted)
            let left = try trash.items(now: at(1))
            #expect(left.map(\.originalPath) == ["b.md"])
        }
    }

    @Test func aRestoreThatLosesTheRaceForTheNameTakesTheNextOne() throws {
        try withVault { vault, url in
            try vault.writeNote("old\n", to: "Notes/a.md")
            try vault.moveToTrash("Notes/a.md", at: at(0))
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items(now: at(1))
            let item = try #require(listed.first)
            try vault.writeNote("new\n", to: "Notes/a.md")
            try vault.writeNote("newer\n", to: "Notes/a (obnoveno).md")
            let path = try trash.restore(item)
            #expect(path == "Notes/a (obnoveno 2).md")
            let taken = try vault.readNote(at: "Notes/a.md")
            let first = try vault.readNote(at: "Notes/a (obnoveno).md")
            let restored = try vault.readNote(at: path)
            #expect(taken == "new\n")
            #expect(first == "newer\n")
            #expect(restored == "old\n")
            #expect(!exists(url, item.trashPath))
        }
    }

    @Test func aFolderNameThatStartsWithACombiningMarkKeepsItsWholeOriginalPath() throws {
        try withVault { vault, url in
            // `/` and the mark after it are one `Character`: the path must be cut by components.
            let name = "\u{301}note"
            try vault.writeNote("a\n", to: "\(name)/a.md")
            let trashPath = try vault.moveToTrash(name)
            #expect(trashPath == ".trash/\(name)")
            let trash = VaultTrash(vault: vault)
            let item = try #require(try trash.items(now: at(0)).first)
            #expect(item.originalPath == "\(name)/a.md")
            // A second file at the same place comes back numbered, inside the same folder.
            try vault.writeNote("b\n", to: "\(name)/a.md")
            let restored = try trash.restore(item)
            #expect(restored == "\(name)/a (obnoveno).md")
            #expect(exists(url, restored))
        }
    }

    @Test func aLockedNoteIsListedByNameAndNeverRead() throws {
        try withVault { vault, url in
            let locked = Data([0xde, 0xad, 0xbe, 0xef])
            let file = url.appendingPathComponent("Secret.md.n62lock")
            try locked.write(to: file)
            try vault.moveToTrash("Secret.md.n62lock", at: at(0))
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items(now: at(1))
            let item = try #require(listed.first)
            #expect(item.originalPath == "Secret.md.n62lock")
            #expect(item.size == 4)
            let restored = try trash.restore(item)
            #expect(restored == "Secret.md.n62lock")
            let back = try Data(contentsOf: file)
            #expect(back == locked)
        }
    }
}
