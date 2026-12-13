import Foundation
import Testing

@testable import VaultKit

/// Nested in `AtomicMoveTests` on purpose: the move mode is a process-wide test hook, and only suites below one
/// serialized suite cannot switch it under each other.
extension AtomicMoveTests {
    @Suite struct RestoreFromTrash {
        private static let modes: [AtomicMove.Mode] = [.native, .withoutRenameFlags, .withoutRenameFlagsAndLinks]

        private func withMode<T>(_ mode: AtomicMove.Mode, _ body: () throws -> T) rethrows -> T {
            AtomicMove.modeBox.set(mode)
            defer { AtomicMove.modeBox.set(.native) }
            return try body()
        }

        @Test(arguments: modes)
        func aFileComesBackToItsPlace(mode: AtomicMove.Mode) throws {
            try withVault { vault, folder in
                try folder.write("Notes/a.md", "one\n")
                let trashPath = try vault.moveToTrash("Notes/a.md")
                try withMode(mode) { try vault.restoreFromTrash(trashPath, to: "Notes/a.md") }
                let data1 = try folder.read("Notes/a.md")
                #expect(data1 == Data("one\n".utf8))
                #expect(!folder.exists(trashPath))
            }
        }

        @Test(arguments: modes)
        func aFolderComesBackWithEverythingInIt(mode: AtomicMove.Mode) throws {
            try withVault { vault, folder in
                try folder.write("Work/Deep/d.md", "deep\n")
                try folder.write("Work/c.md", "c\n")
                let trashPath = try vault.moveToTrash("Work")
                try withMode(mode) { try vault.restoreFromTrash(trashPath, to: "Work") }
                let data2 = try folder.read("Work/Deep/d.md")
                #expect(data2 == Data("deep\n".utf8))
                let data3 = try folder.read("Work/c.md")
                #expect(data3 == Data("c\n".utf8))
                #expect(!folder.exists(trashPath))
            }
        }

        @Test(arguments: modes)
        func anExistingDestinationIsNeverReplaced(mode: AtomicMove.Mode) throws {
            try withVault { vault, folder in
                try folder.write("a.md", "old\n")
                let trashPath = try vault.moveToTrash("a.md")
                try folder.write("a.md", "new\n")
                withMode(mode) {
                    #expect(throws: VaultError.alreadyExists("a.md")) {
                        try vault.restoreFromTrash(trashPath, to: "a.md")
                    }
                }
                let data4 = try folder.read("a.md")
                #expect(data4 == Data("new\n".utf8))
                let data5 = try folder.read(trashPath)
                #expect(data5 == Data("old\n".utf8))
            }
        }

        @Test(arguments: modes)
        func anExistingFolderIsNotMergedWithTheRestoredOne(mode: AtomicMove.Mode) throws {
            try withVault { vault, folder in
                try folder.write("Work/c.md", "c\n")
                let trashPath = try vault.moveToTrash("Work")
                try folder.write("Work/other.md", "other\n")
                withMode(mode) {
                    #expect(throws: VaultError.alreadyExists("Work")) {
                        try vault.restoreFromTrash(trashPath, to: "Work")
                    }
                }
                #expect(folder.exists(trashPath + "/c.md"))
                #expect(!folder.exists("Work/c.md"))
            }
        }

        @Test(arguments: modes)
        func ofSeveralRestoresToOneDestinationExactlyOneWins(mode: AtomicMove.Mode) throws {
            try withVault { vault, folder in
                var trashPaths: [String] = []
                for index in 0..<8 {
                    try folder.write("Src/n\(index).md", "n\(index)\n")
                    trashPaths.append(try vault.moveToTrash("Src/n\(index).md"))
                }
                let outcomes = RaceOutcomes()
                let sources = trashPaths
                withMode(mode) {
                    DispatchQueue.concurrentPerform(iterations: sources.count) { index in
                        do {
                            try vault.restoreFromTrash(sources[index], to: "Back/target.md")
                            outcomes.record(won: true)
                        } catch let error as VaultError where error == .alreadyExists("Back/target.md") {
                            outcomes.record(won: false)
                        } catch {
                            outcomes.record(won: nil)
                        }
                    }
                }
                #expect(outcomes.snapshot.won == 1)
                #expect(outcomes.snapshot.lost == trashPaths.count - 1)
                #expect(outcomes.snapshot.failed == 0)
                // The losers are still in the trash, nothing got lost.
                let stillThere = trashPaths.filter { folder.exists($0) }
                #expect(stillThere.count == trashPaths.count - 1)
            }
        }

        @Test func rolesComeBackWhenNobodyTookThem() throws {
            try withVault { vault, folder in
                try folder.write("Journal/2026-01-01.md", "d\n")
                try folder.write("Areas/x.md", "x\n")
                try vault.setFolderRole(.journal, to: "Journal")
                try vault.setFolderRole(.areas, to: "Areas")
                let roles: [FolderRole: String] = [.journal: "Journal", .areas: "Areas"]
                let journalTrash = try vault.moveToTrash("Journal")
                let areasTrash = try vault.moveToTrash("Areas")
                #expect(vault.folderRoles.isEmpty)
                try folder.mkdir("Elsewhere")
                // Somebody chose another folder for the role meanwhile.
                try vault.setFolderRole(.areas, to: "Elsewhere")
                try vault.restoreFromTrash(journalTrash, to: "Journal", roles: roles.filter { $0.key == .journal })
                try vault.restoreFromTrash(areasTrash, to: "Areas", roles: roles.filter { $0.key == .areas })
                #expect(vault.folderRoles[.journal] == "Journal")
                #expect(vault.folderRoles[.areas] == "Elsewhere")
                #expect(Vault.reopenedRoles(at: folder) == vault.folderRoles)
            }
        }

        @Test func aSwitchedOffRoleIsNotGivenBack() throws {
            try withVault { vault, folder in
                try folder.write("Journal/a.md", "d\n")
                try vault.setFolderRole(.journal, to: "Journal")
                let trashPath = try vault.moveToTrash("Journal")
                try vault.setFolderRole(.journal, unused: true)
                try vault.restoreFromTrash(trashPath, to: "Journal", roles: [.journal: "Journal"])
                #expect(vault.folderRoles[.journal] == nil)
                #expect(vault.folderRoles.isUnused(.journal))
            }
        }

        @Test func aRoleBelowTheRestoredFolderComesBack() throws {
            try withVault { vault, folder in
                try folder.write("Life/Inbox/a.md", "i\n")
                try vault.setFolderRole(.inbox, to: "Life/Inbox")
                let trashPath = try vault.moveToTrash("Life")
                try vault.restoreFromTrash(trashPath, to: "Life", roles: [.inbox: "Life/Inbox"])
                #expect(vault.folderRoles[.inbox] == "Life/Inbox")
                #expect(vault.folder(for: .inbox) == "Life/Inbox")
            }
        }

        @Test func onlyThingsInTheTrashCanBeRestoredAndNotIntoIt() throws {
            try withVault { vault, folder in
                try folder.write("a.md", "a\n")
                try folder.write("b.md", "b\n")
                let trashPath = try vault.moveToTrash("a.md")
                #expect(throws: VaultError.invalidPath("b.md")) { try vault.restoreFromTrash("b.md", to: "c.md") }
                #expect(throws: VaultError.invalidPath(".trash")) { try vault.restoreFromTrash(".trash", to: "c.md") }
                #expect(throws: VaultError.invalidPath(".note62/vault.json")) {
                    try vault.restoreFromTrash(".note62/vault.json", to: "c.md")
                }
                #expect(throws: VaultError.invalidPath(".trash/x.md")) {
                    try vault.restoreFromTrash(trashPath, to: ".trash/x.md")
                }
                #expect(throws: VaultError.invalidPath(".note62/x.md")) {
                    try vault.restoreFromTrash(trashPath, to: ".note62/x.md")
                }
                #expect(throws: VaultError.invalidPath("../x.md")) {
                    try vault.restoreFromTrash(trashPath, to: "../x.md")
                }
                #expect(throws: VaultError.invalidPath(".trash/../b.md")) {
                    try vault.restoreFromTrash(".trash/../b.md", to: "c.md")
                }
                #expect(folder.exists(trashPath))
                #expect(folder.exists("b.md"))
            }
        }

        @Test func aMissingItemIsNotFound() throws {
            try withVault { vault, _ in
                try vault.writeNote("a\n", to: "a.md")
                _ = try vault.moveToTrash("a.md")
                #expect(throws: VaultError.notFound(".trash/ghost.md")) {
                    try vault.restoreFromTrash(".trash/ghost.md", to: "ghost.md")
                }
            }
        }

        @Test func aLinkInTheParentOfTheDestinationIsRefused() throws {
            try withVault { vault, folder in
                let outside = try TempFolder("outside")
                defer { outside.cleanup() }
                try folder.write("a.md", "a\n")
                let trashPath = try vault.moveToTrash("a.md")
                try folder.symlink("Out", to: outside.url.path)
                #expect(throws: VaultError.symbolicLink("Out/a.md")) {
                    try vault.restoreFromTrash(trashPath, to: "Out/a.md")
                }
                #expect(!FileManager.default.fileExists(atPath: outside.path("a.md")))
                #expect(folder.exists(trashPath))
            }
        }
    }
}

/// Counts what the competing restores did.
private struct Counts {
    let won: Int
    let lost: Int
    let failed: Int
}

private final class RaceOutcomes: @unchecked Sendable {
    private let lock = NSLock()
    private var won = 0
    private var lost = 0
    private var failed = 0

    func record(won didWin: Bool?) {
        lock.lock()
        defer { lock.unlock() }
        switch didWin {
        case true?: won += 1
        case false?: lost += 1
        case nil: failed += 1
        }
    }

    var snapshot: Counts {
        lock.lock()
        defer { lock.unlock() }
        return Counts(won: won, lost: lost, failed: failed)
    }
}

extension Vault {
    /// The roles as another opener of the folder reads them from `vault.json`.
    fileprivate static func reopenedRoles(at folder: TempFolder) -> FolderRoles? {
        (try? Vault.open(at: folder.url))?.folderRoles
    }
}
