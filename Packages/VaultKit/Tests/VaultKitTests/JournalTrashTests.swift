import Foundation
import Testing

@testable import VaultKit

/// The mark of a journal goes into the trash with its folder and comes back with it (ADR 0015).
@Suite struct JournalTrashTests {
    private static let trip = JournalSettings(path: "Trip", lockAfter: 300, recordPlace: true, agents: true)
    private static let store = ".trash/.trash-journals"

    private func withJournal(
        _ settings: JournalSettings = trip, _ body: (Vault, TempFolder, JournalStore) throws -> Void
    ) throws {
        try withVault { vault, folder in
            try folder.write(settings.path + "/a.md", "a\n")
            try folder.write(settings.path + "/2026/b.md", "b\n")
            try JournalStore(vault: vault).save(settings)
            try body(vault, folder, JournalStore(vault: vault))
        }
    }

    private func at(_ path: String, _ settings: JournalSettings = trip) -> JournalSettings {
        var moved = settings
        moved.path = path
        return moved
    }

    @Test func theFolderComesBackAsAJournal() throws {
        try withJournal { vault, folder, journals in
            let trashed = try vault.moveToTrash("Trip")
            #expect(journals.marks() == JournalMarks(journals: [], isDamaged: false))
            #expect(try vault.listTrash().map(\.path).sorted() == [".trash/Trip/2026/b.md", ".trash/Trip/a.md"])
            try vault.restoreFromTrash(trashed, to: "Trip")
            #expect(journals.marks().journals == [Self.trip])
            #expect(!folder.exists(Self.store))
        }
    }

    @Test func aJournalInsideADeletedFolderComesBackWithIt() throws {
        try withJournal(at("Life/Old/Trip")) { vault, folder, journals in
            try folder.write("Life/Note.md")
            let trashed = try vault.moveToTrash("Life")
            #expect(journals.marks().journals.isEmpty)
            try vault.restoreFromTrash(trashed, to: "Years")
            #expect(journals.marks().journals == [at("Years/Old/Trip")])
            #expect(!folder.exists(Self.store))
        }
    }

    @Test(arguments: ["Trip", "Life/Trip", "Life"])
    func anEmptyJournalKeepsItsMarkWhenTheTrashIsListed(trashed: String) throws {
        try withVault { vault, folder in
            let journal = trashed == "Trip" ? "Trip" : "Life/Trip"
            try folder.mkdir(journal)
            let journals = JournalStore(vault: vault)
            try journals.save(at(journal))
            let target = try vault.moveToTrash(trashed)
            #expect(try vault.listTrash().isEmpty)
            _ = try vault.listTrash()
            try vault.restoreFromTrash(target, to: trashed)
            #expect(journals.marks().journals == [at(journal)])

            // When the empty folder goes, so does its mark.
            _ = try vault.moveToTrash(trashed)
            vault.removeEmptyTrashFolders()
            #expect(!folder.exists(Self.store))
        }
    }

    @Test func anotherFolderOfTheTrashIsNoJournal() throws {
        try withJournal(at("Life/Trip")) { vault, folder, journals in
            _ = try vault.moveToTrash("Life/Trip")
            try folder.write("Life/Note.md")
            let life = try vault.moveToTrash("Life")
            try folder.write("Other/Note.md")
            try vault.restoreFromTrash(try vault.moveToTrash("Other"), to: "Other")
            // The journal went alone: `Life` itself was never one.
            #expect(life == ".trash/Life 2")
            try vault.restoreFromTrash(life, to: "Life")
            #expect(journals.marks().journals.isEmpty)
            try vault.restoreFromTrash(".trash/Life/Trip", to: "Life/Trip")
            #expect(journals.marks().journals == [at("Life/Trip")])
        }
    }

    @Test func oneFileBringsTheJournalAndTheOthersFollow() throws {
        try withJournal { vault, folder, journals in
            _ = try vault.moveToTrash("Trip")
            try vault.restoreFromTrash(".trash/Trip/2026/b.md", to: "Trip/2026/b.md")
            #expect(journals.marks().journals == [Self.trip])
            // It is the same journal again: a change of its settings holds, also for what is still in the trash.
            try journals.save(JournalSettings(path: "Trip", lockAfter: 60))
            try vault.restoreFromTrash(".trash/Trip/a.md", to: "Trip/a.md")
            #expect(journals.marks().journals == [JournalSettings(path: "Trip")])
            vault.removeEmptyTrashFolders()
            #expect(!folder.exists(Self.store))
        }
    }

    @Test func underAnotherNameItIsAJournalToo() throws {
        try withJournal { vault, folder, journals in
            let trashed = try vault.moveToTrash("Trip")
            try folder.write("Trip/plain.md")
            #expect(throws: VaultError.alreadyExists("Trip")) { try vault.restoreFromTrash(trashed, to: "Trip") }
            // An ordinary folder does not become a journal, and the entry does not come into it.
            #expect(throws: VaultError.alreadyExists("Trip")) {
                try vault.restoreFromTrash(trashed + "/a.md", to: "Trip/a.md")
            }
            #expect(journals.marks().journals.isEmpty)
            try vault.restoreFromTrash(trashed + "/a.md", to: "Trip (obnoveno)/a.md")
            #expect(journals.marks().journals == [at("Trip (obnoveno)")])
            try vault.restoreFromTrash(trashed, to: "Norway")
            #expect(journals.marks().journals == [at("Norway"), at("Trip (obnoveno)")])
            #expect(!folder.exists(Self.store))
        }
    }

    @Test func aNumberInTheTrashDoesNotLoseTheMark() throws {
        try withJournal { vault, folder, journals in
            try folder.write(".trash/Trip/older.md")
            let trashed = try vault.moveToTrash("Trip")
            #expect(trashed == ".trash/Trip 2")
            try vault.restoreFromTrash(trashed + "/a.md", to: "Trip 2/a.md")
            #expect(journals.marks().journals == [at("Trip 2")])
        }
    }

    @Test func theSettingsOfANewJournalAreNotOverwritten() throws {
        try withJournal { vault, folder, journals in
            let trashed = try vault.moveToTrash("Trip")
            try folder.write("Trip/new.md")
            let new = JournalSettings(path: "Trip", lockAfter: 0, suggestions: false)
            try journals.save(new)
            try vault.restoreFromTrash(trashed + "/a.md", to: "Trip/a.md")
            #expect(journals.marks().journals == [new])

            // Both in the trash: the more careful settings come back.
            let second = try vault.moveToTrash("Trip")
            try vault.restoreFromTrash(second, to: "Trip")
            #expect(
                journals.marks().journals == [
                    JournalSettings(path: "Trip", lockAfter: 0, suggestions: false, recordPlace: false, agents: false)
                ])
        }
    }

    @Test func anEmptiedTrashKeepsNoMark() throws {
        try withJournal { vault, folder, journals in
            _ = try vault.moveToTrash("Trip")
            #expect(folder.exists(Self.store))
            let entries = try vault.listTrash()
            _ = vault.deleteFromTrash([entries[0]], requireRecord: false)
            #expect(folder.exists(Self.store))
            _ = vault.deleteFromTrash([entries[1]], requireRecord: false)
            #expect(!folder.exists(Self.store))
            // A journal made later has nothing of the old one.
            try folder.write("Trip/new.md")
            try vault.restoreFromTrash(try vault.moveToTrash("Trip"), to: "Trip")
            #expect(journals.marks().journals.isEmpty)
        }
    }

    @Test func aMarkThatLeavesWhileItsEntriesAreInTheTrashStaysWithThem() throws {
        try withJournal { vault, folder, journals in
            // One by one, like a synchronization deletes them.
            _ = try vault.moveToTrash("Trip/a.md")
            _ = try vault.moveToTrash("Trip/2026/b.md")
            #expect(!folder.exists(Self.store), "the journal is still there")
            try journals.remove("Trip")
            try FileManager.default.removeItem(atPath: folder.path("Trip"))
            try vault.restoreFromTrash(".trash/Trip/a.md", to: "Trip/a.md")
            #expect(journals.marks().journals == [Self.trip])
        }
    }

    @Test func aRenamedJournalLeavesItsMarkToItsOldEntries() throws {
        try withJournal { vault, _, journals in
            _ = try vault.moveToTrash("Trip/a.md")
            try journals.moving(from: "Trip", to: "Norway") { try vault.move(from: "Trip", to: "Norway") }
            try vault.restoreFromTrash(".trash/Trip/a.md", to: "Trip/a.md")
            #expect(journals.marks().journals == [at("Norway"), Self.trip])
        }
    }

    @Test func aFailedRestoreLeavesNoMark() throws {
        try withJournal(at("Life/Trip")) { vault, folder, journals in
            let trashed = try vault.moveToTrash("Life")
            try folder.write("Life")
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed, to: "Life") }
            #expect(journals.marks().journals.isEmpty)
            #expect(folder.exists(Self.store))
        }
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aMarkThatCannotFollowStopsTheMove() throws {
        try withJournal { vault, folder, journals in
            try folder.mkdir(Self.store)
            chmod(folder.path(Self.store), 0o500)
            defer { chmod(folder.path(Self.store), 0o700) }
            #expect(throws: VaultError.self) { try vault.moveToTrash("Trip") }
            #expect(folder.exists("Trip/a.md"))
            #expect(journals.marks().journals == [Self.trip])

            chmod(folder.path(Self.store), 0o700)
            let trashed = try vault.moveToTrash("Trip")
            chmod(folder.path(".note62/journals"), 0o500)
            defer { chmod(folder.path(".note62/journals"), 0o700) }
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed, to: "Trip") }
            #expect(!folder.exists("Trip") && folder.exists(trashed))
        }
    }

    @Test func aDamagedMarkInTheTrashStopsOnlyItsJournal() throws {
        try withJournal { vault, folder, _ in
            let trashed = try vault.moveToTrash("Trip")
            try folder.write(Self.store + "/\(JournalStore.identifier(for: "Trip")).json", "not json")
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed + "/a.md", to: "Trip/a.md") }
            try folder.write("Note.md")
            try vault.restoreFromTrash(try vault.moveToTrash("Note.md"), to: "Note.md")
            #expect(JournalAgentAccess(vault: vault).closedInTrash().isWholeVault)
        }
    }

    @Test(
        .enabled(if: geteuid() != 0, "root ignores the permissions"), arguments: [Self.store, ".note62/journals"])
    func aFolderOfMarksThatCannotBeReadStopsTheRestore(marks: String) throws {
        try withJournal { vault, folder, journals in
            let trashed = try vault.moveToTrash("Trip")
            chmod(folder.path(marks), 0)
            defer { chmod(folder.path(marks), 0o700) }
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed + "/a.md", to: "Trip/a.md") }
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed, to: "Trip") }
            #expect(!folder.exists("Trip") && folder.exists(trashed + "/a.md"))

            chmod(folder.path(marks), 0o700)
            try vault.restoreFromTrash(trashed, to: "Trip")
            #expect(journals.marks().journals == [Self.trip])
        }
    }

    /// What cannot be read is not empty: neither a listing nor a clean-up forgets a journal because of it.
    @Test(
        .enabled(if: geteuid() != 0, "root ignores the permissions"),
        arguments: [".trash/Life 2", ".trash/Life 2/Trip", ".trash/.trash-times.log"])
    func aTrashThatCannotBeReadIsNotEmpty(unreadable: String) throws {
        try withJournal(at("Life/Trip")) { vault, folder, journals in
            // The name in the trash is another one, so only the note of the ledger tells the place.
            try folder.write("Life/x.md")
            _ = try vault.moveToTrash("Life/x.md")
            let trashed = try vault.moveToTrash("Life")
            #expect(trashed == ".trash/Life 2")
            chmod(folder.path(unreadable), 0)
            defer { chmod(folder.path(unreadable), 0o700) }
            _ = try vault.listTrash()
            vault.removeEmptyTrashFolders()
            if unreadable != ".trash/Life 2/Trip" {
                #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed, to: "Life") }
                #expect(!folder.exists("Life/Trip") && journals.marks().journals.isEmpty)
            }

            chmod(folder.path(unreadable), 0o700)
            _ = try vault.listTrash()
            try vault.restoreFromTrash(trashed, to: "Life")
            #expect(journals.marks().journals == [at("Life/Trip")])
        }
    }

    // What cannot be read or written stops the step, and nothing changes.

    @Test func aRestoreIsRefusedWhileTheProtectionIsNotKnown() throws {
        try withJournal { vault, folder, journals in
            let locked = ".note62/locked-folders/"
            try folder.write(locked + ".\(JournalStore.identifier(for: "Trip")).json.icloud")
            let trashed = try vault.moveToTrash("Trip")
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed, to: "Norway") }
            #expect(folder.exists(trashed + "/a.md") && !folder.exists("Norway"))
            #expect(journals.marks().journals.isEmpty)
            // At its own place the mark speaks for it when it arrives.
            try vault.restoreFromTrash(trashed, to: "Trip")
            #expect(journals.marks().journals == [Self.trip])
        }
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aJournalWhosePlaceCannotBeNotedStays() throws {
        try withJournal { vault, folder, journals in
            try folder.write("Trip.md")
            _ = try vault.moveToTrash("Trip.md")
            try folder.write(".trash/Trip/older.md")
            chmod(folder.path(".trash/.trash-times.log"), 0o400)
            defer { chmod(folder.path(".trash/.trash-times.log"), 0o600) }
            for path in ["Trip", "Trip/2026", "Trip/a.md"] {
                #expect(throws: VaultError.self) { try vault.moveToTrash(path) }
            }
            #expect(throws: VaultError.self) { try vault.moveToTrash("Trip/a.md", ifUnchangedFrom: "a") }
            #expect(folder.exists("Trip/a.md") && folder.exists("Trip/2026/b.md"))
            #expect(journals.marks().journals == [Self.trip] && !folder.exists(Self.store))
            // Anything else goes, its moment is only seen later.
            try folder.write("Note.md")
            _ = try vault.moveToTrash("Note.md")
        }
    }

    @Test func aJournalStaysWhileTheNotesOfTheTrashAreOfANewerVersion() throws {
        try withJournal { vault, folder, journals in
            try folder.write(".trash/.trash-times.json", #"{"version":99}"#)
            #expect(throws: VaultError.self) { try vault.moveToTrash("Trip") }
            #expect(folder.exists("Trip/a.md") && !folder.exists(Self.store))
            #expect(journals.marks().journals == [Self.trip])
        }
    }

    @Test func theSearchOfAFreeNameEnds() throws {
        try withJournal { vault, folder, journals in
            let trashed = try vault.moveToTrash("Trip") + "/a.md"
            try folder.write("Trip/other.md")
            try folder.write("Trip (obnoveno)/a.md", "somebody's\n")
            let path = try vault.restoreFromTrash(trashed, near: "Trip/a.md") { !folder.exists($0) }
            #expect(path == "Trip (obnoveno 2)/a.md")
            #expect(journals.marks().journals == [at("Trip (obnoveno 2)")])
        }
    }

    @Test func aDamagedMarkOfTheVaultStopsFoldersOnly() throws {
        try withJournal { vault, folder, journals in
            let trashed = try vault.moveToTrash("Trip")
            let damaged = ".note62/journals/\(JournalStore.identifier(for: "Life")).json"
            try folder.write(damaged, "not json")
            try folder.write("Life/x.md")
            #expect(throws: VaultError.self) { try vault.moveToTrash("Life") }
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed, to: "Trip") }
            #expect(folder.exists("Life/x.md") && folder.exists(trashed) && !folder.exists("Trip"))
            _ = try vault.moveToTrash("Life/x.md")
            // It is not removed either while something in the trash may be of its journal.
            #expect(throws: VaultError.self) {
                try journals.keepForTrash(markNamed: "\(JournalStore.identifier(for: "Life")).json")
            }
        }
    }

    @Test func aDamagedMarkInTheTrashIsNotReplaced() throws {
        try withJournal { vault, folder, journals in
            _ = try vault.moveToTrash("Trip")
            let mark = Self.store + "/\(JournalStore.identifier(for: "Trip")).json"
            try folder.write(mark, "not json")
            try folder.write("Trip/new.md")
            try journals.save(Self.trip)
            #expect(throws: VaultError.self) { try vault.moveToTrash("Trip") }
            #expect(folder.exists("Trip/new.md") && journals.marks().journals == [Self.trip])
            #expect(try folder.read(mark) == Data("not json".utf8))
        }
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aFolderThatCannotBeListedIsNotEmpty() throws {
        try withJournal { vault, folder, journals in
            let trashed = try vault.moveToTrash("Trip")
            try folder.write("Trip/plain.md")
            chmod(folder.path("Trip"), 0o300)
            defer { chmod(folder.path("Trip"), 0o700) }
            #expect(throws: VaultError.self) { try vault.restoreFromTrash(trashed + "/a.md", to: "Trip/a.md") }
            #expect(journals.marks().journals.isEmpty && folder.exists(trashed + "/a.md"))
        }
    }

    @Test func theMarksOfTheTrashAreNoItems() throws {
        try withJournal { vault, folder, _ in
            _ = try vault.moveToTrash("Trip")
            let mark = Self.store + "/\(JournalStore.identifier(for: "Trip")).json"
            #expect(folder.exists(mark))
            #expect(throws: VaultError.invalidPath(mark)) { try vault.restoreFromTrash(mark, to: "x.json") }
            try folder.write(".trash-journals/a.md")
            #expect(try vault.moveToTrash(".trash-journals") == ".trash/.trash-journals 2")
        }
    }

    @Test func aProtectedJournalStaysProtectedUnderAnotherName() throws {
        try withJournal { vault, folder, _ in
            let protected = { ".note62/locked-folders/\(JournalStore.identifier(for: $0)).json" }
            try folder.write(protected("Trip"), #"{"version":1,"path":"Trip"}"#)
            let trashed = try vault.moveToTrash("Trip")
            #expect(JournalAgentAccess(vault: vault).closedInTrash().folders == ["Trip"])
            try vault.restoreFromTrash(trashed, to: "Norway")
            #expect(folder.exists(protected("Norway")))
            #expect(JournalAgentAccess(vault: vault).isClosed("Norway/a.md"))
        }
    }

    @Test func theNextNameChangesWhatIsTaken() {
        #expect(Vault.restoredPath("Trip/a.md", level: 2, number: 1) == "Trip/a (obnoveno).md")
        #expect(Vault.restoredPath("Trip/a.md", level: 2, number: 2) == "Trip/a (obnoveno 2).md")
        #expect(Vault.restoredPath("Life/v1.2/2026/a.md", level: 2, number: 1) == "Life/v1.2 (obnoveno)/2026/a.md")
    }
}
