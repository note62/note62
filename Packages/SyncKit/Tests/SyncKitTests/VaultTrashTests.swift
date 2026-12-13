import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct VaultTrashTests {
    private func withVault(_ body: (Vault, URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(try Vault.open(at: url), url)
    }

    private func exists(_ url: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }

    @Test func aFileIsCountedAsTrashedWhenItsFolderChangedLast() {
        let old = Date(timeIntervalSince1970: 1_000)
        let moved = Date(timeIntervalSince1970: 9_000)
        // A note that was not touched for a year, in a folder that was trashed just now.
        #expect(VaultTrash.trashedAt(file: old, folders: [moved, old]) == moved)
        #expect(VaultTrash.trashedAt(file: moved, folders: [old]) == moved)
        #expect(VaultTrash.trashedAt(file: old, folders: []) == old)
    }

    @Test func notesOfATrashedFolderAreNotEmptiedBeforeTheLimit() throws {
        try withVault { vault, url in
            try vault.writeNote("a\n", to: "Work/Deep/a.md")
            try vault.writeNote("b\n", to: "Work/b.md")
            try vault.moveToTrash("Work")
            let trash = VaultTrash(vault: vault)
            let items = try trash.items()
            #expect(items.count == 2)
            // The moment of the move, not the age of the notes, starts the 30 days.
            let early = try trash.emptyExpired(now: Date().addingTimeInterval(29 * 86400))
            #expect(early == 0)
            #expect(exists(url, ".trash/Work/Deep/a.md"))
            let late = try trash.emptyExpired(now: Date().addingTimeInterval(31 * 86400))
            #expect(late == 2)
            let left = try trash.items()
            #expect(left.isEmpty)
        }
    }

    @Test func emptyingTheTrashRemovesEverythingIncludingFolders() throws {
        try withVault { vault, url in
            try vault.writeNote("a\n", to: "Work/Deep/a.md")
            try vault.writeNote("b\n", to: "b.md")
            try vault.moveToTrash("Work")
            try vault.moveToTrash("b.md")
            let trash = VaultTrash(vault: vault)
            let removed = try trash.emptyAll()
            #expect(removed == 2)
            let left = try trash.items()
            #expect(left.isEmpty)
            #expect(!exists(url, ".trash/Work"))
            let again = try trash.emptyAll()
            #expect(again == 0)
        }
    }

    @Test func deletingOneFileKeepsTheOthers() throws {
        try withVault { vault, _ in
            try vault.writeNote("a\n", to: "a.md")
            try vault.writeNote("b\n", to: "b.md")
            try vault.moveToTrash("a.md")
            try vault.moveToTrash("b.md")
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items()
            let doomed = try #require(listed.first { $0.originalPath == "a.md" })
            try trash.deletePermanently(doomed)
            let left = try trash.items()
            #expect(left.map(\.originalPath) == ["b.md"])
        }
    }

    @Test func aRestoreThatLosesTheRaceForTheNameTakesTheNextOne() throws {
        try withVault { vault, url in
            try vault.writeNote("old\n", to: "Notes/a.md")
            try vault.moveToTrash("Notes/a.md")
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items()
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

    @Test func aLockedNoteIsListedByNameAndNeverRead() throws {
        try withVault { vault, url in
            let locked = Data([0xde, 0xad, 0xbe, 0xef])
            let file = url.appendingPathComponent("Secret.md.n62lock")
            try locked.write(to: file)
            try vault.moveToTrash("Secret.md.n62lock")
            let trash = VaultTrash(vault: vault)
            let listed = try trash.items()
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
