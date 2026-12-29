import Foundation
import Testing

@testable import VaultKit

/// The marks of journals, `.note62/journals/<id>.json` (ADR 0015).
@Suite struct JournalStoreTests {
    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        String(bytes: try folder.read(".note62/journals/\(JournalStore.identifier(for: path)).json"), encoding: .utf8)
            ?? ""
    }

    private func file(_ path: String) -> String { ".note62/journals/\(JournalStore.identifier(for: path)).json" }

    @Test func aMarkIsWrittenReadAndRemoved() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            #expect(store.marks() == JournalMarks(journals: [], isDamaged: false))

            try store.save(JournalSettings(path: "Trip"))
            let saved = JournalSettings(
                path: "Trip", lockAfter: 60, suggestions: true, recordPlace: false, agents: false)
            #expect(store.marks() == JournalMarks(journals: [saved], isDamaged: false))
            #expect(store.settings(of: "Trip") == saved)
            // The identifier of a locked folder: SHA-256 of the path, 16 bytes.
            #expect(JournalStore.identifier(for: "Trip") == "bd13d5a0906be48ef7377331f9af5ae9")

            try store.remove("Trip")
            #expect(store.marks().journals.isEmpty)
            #expect(!folder.exists(file("Trip")))
        }
    }

    @Test func unknownKeysSurviveAChange() throws {
        try withVault { vault, folder in
            try folder.write(file("Trip"), #"{"version":1,"path":"Trip","lockAfter":300,"color":"red"}"#)
            let store = JournalStore(vault: vault)
            var settings = try #require(store.settings(of: "Trip"))
            #expect(settings.lockAfter == 300 && settings.suggestions && !settings.agents)
            settings.agents = true
            try store.save(settings)
            #expect(try text(folder, "Trip").contains("\"color\" : \"red\""))
            #expect(store.settings(of: "Trip")?.agents == true)
        }
    }

    @Test(arguments: [
        #"{"version":2,"path":"Trip"}"#,
        #"{"version":1}"#,
        #"{"version":1,"path":"Trip","lockAfter":7}"#,
        #"{"version":1,"path":"Trip","agents":"yes"}"#,
        #"{"version":1,"path":"Other"}"#,
        "not json",
    ])
    func aMarkThatCannotBeUnderstoodIsReported(content: String) throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try store.save(JournalSettings(path: "Good"))
            try folder.write(file("Trip"), content)
            let marks = store.marks()
            #expect(marks.isDamaged)
            #expect(marks.journals.map(\.path) == ["Good"])
        }
    }

    @Test func anEvictedOrLinkedMarkIsReported() throws {
        try withVault { vault, folder in
            try folder.write(".note62/journals/.abc.json.icloud")
            #expect(JournalStore(vault: vault).marks().isDamaged)
        }
        try withVault { vault, folder in
            try folder.write("elsewhere.json", #"{"version":1,"path":"Trip"}"#)
            try folder.mkdir(".note62/journals")
            try folder.symlink(file("Trip"), to: folder.path("elsewhere.json"))
            #expect(JournalStore(vault: vault).marks().isDamaged)
        }
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func marksThatCannotBeReachedAreReportedNotTakenForNone() throws {
        try withVault { vault, folder in
            try JournalStore(vault: vault).save(JournalSettings(path: "Trip"))
            let metadata = folder.path(".note62")
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: metadata)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata) }
            #expect(JournalStore(vault: vault).marks() == JournalMarks(journals: [], isDamaged: true))
        }
    }

    @Test func temporaryAndForeignFilesAreSkipped() throws {
        try withVault { vault, folder in
            try folder.write(".note62/journals/.n62tmp-1")
            try folder.write(".note62/journals/readme.txt")
            #expect(JournalStore(vault: vault).marks() == JournalMarks(journals: [], isDamaged: false))
        }
    }

    @Test func aJournalCoversWhatIsBelowIt() throws {
        try withVault { vault, _ in
            let store = JournalStore(vault: vault)
            try store.save(JournalSettings(path: "Areas/Trip"))
            #expect(store.settings(containing: "Areas/Trip/2026/2026-12-29.md")?.path == "Areas/Trip")
            #expect(store.settings(containing: "areas/TRIP")?.path == "Areas/Trip")
            #expect(store.settings(containing: "Areas/Trips/a.md") == nil)
            #expect(store.settings(containing: "Areas") == nil)
        }
    }

    @Test(arguments: [
        "", ".trash/Old", ".note62/x", "Archive", "templates", "Daily Notes", "Trip/Inner", "trip", "Top",
    ])
    func aFolderThatCannotBeAJournalIsRefused(path: String) throws {
        try withVault { vault, _ in
            let store = JournalStore(vault: vault)
            try store.save(JournalSettings(path: "Trip"))
            try store.save(JournalSettings(path: "Top/Sub"))
            #expect(throws: VaultError.self) {
                try store.create(JournalSettings(path: path), forbidding: ["Archive", "Templates", "Daily Notes"])
            }
        }
    }

    @Test func aFreeFolderBecomesAJournal() throws {
        try withVault { vault, _ in
            let store = JournalStore(vault: vault)
            try store.create(JournalSettings(path: "Trip"), forbidding: ["Archive"])
            #expect(store.marks().journals.map(\.path) == ["Trip"])
        }
    }

    @Test func aRenameTakesTheMarksAlong() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try folder.write(file("Areas/Trip"), #"{"version":1,"path":"Areas/Trip","lockAfter":0,"color":"red"}"#)
            try store.save(JournalSettings(path: "Areas/Work", agents: true))
            try store.save(JournalSettings(path: "Areas2"))

            try store.move(from: "Areas", to: "Life")
            #expect(store.marks().journals.map(\.path) == ["Areas2", "Life/Trip", "Life/Work"])
            #expect(store.settings(of: "Life/Trip")?.lockAfter == 0)
            #expect(try text(folder, "Life/Trip").contains("color"))
            #expect(!folder.exists(file("Areas/Trip")))

            try store.remove("Life")
            #expect(store.marks().journals.map(\.path) == ["Areas2"])
        }
    }

    @Test func aRenameThatOnlyChangesTheCaseKeepsTheMark() throws {
        try withVault { vault, _ in
            let store = JournalStore(vault: vault)
            try store.save(JournalSettings(path: "trip"))
            try store.move(from: "trip", to: "Trip")
            #expect(store.marks().journals.map(\.path) == ["Trip"])
        }
    }

    private struct Failure: Error {}

    @Test func aMoveTakesTheMarksAlongWithTheirUnknownKeys() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try folder.write(file("Areas/Trip"), #"{"version":1,"path":"Areas/Trip","agents":true,"color":"red"}"#)
            try store.save(JournalSettings(path: "Areas2"))
            // The new mark is there before the folder moves.
            let result = try store.moving(from: "Areas", to: "Life") { store.settings(of: "Life/Trip")?.agents }
            #expect(result == true)
            #expect(store.marks().journals.map(\.path) == ["Areas2", "Life/Trip"])
            #expect(try text(folder, "Life/Trip").contains("color"))
        }
    }

    @Test func aFailedMoveLeavesTheMarksAsTheyWere() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try folder.write("Areas/Trip/2026-12-29.md", "x")
            try store.save(JournalSettings(path: "Areas/Trip"))
            // A mark left without its folder under the new path comes back too.
            try store.save(JournalSettings(path: "Life/Trip", lockAfter: 0))
            #expect(throws: Failure.self) { try store.moving(from: "Areas", to: "Life") { throw Failure() } }
            #expect(store.marks().journals.map(\.path) == ["Areas/Trip", "Life/Trip"])
            #expect(store.settings(of: "Life/Trip")?.lockAfter == 0)
        }
    }

    /// A mark that outlived its folder counts again once a folder of that name is there.
    @Test(arguments: [("Trips/Norway", "Diary"), ("Trips", "Diary/Norway")])
    func aLeftMarkOfTheDestinationDoesNotNestTheJournals(moved: String, left: String) throws {
        try withVault { vault, _ in
            let store = JournalStore(vault: vault)
            try store.save(JournalSettings(path: moved))
            try store.save(JournalSettings(path: left))
            var ran = false
            #expect(throws: JournalMoveError.nested) { try store.moving(from: "Trips", to: "Diary") { ran = true } }
            #expect(!ran)
            #expect(Set(store.marks().journals.map(\.path)) == [moved, left])
        }
    }

    /// Two devices may write the same folder in another case.
    @Test func aRenameOfTheCaseKeepsTheMarksThatHaveItAlready() throws {
        try withVault { vault, _ in
            let store = JournalStore(vault: vault)
            try store.save(JournalSettings(path: "Trips/A"))
            try store.save(JournalSettings(path: "trips/B"))
            try store.moving(from: "Trips", to: "trips") {}
            #expect(store.marks().journals.map(\.path) == ["trips/A", "trips/B"])
        }
    }

    /// On a case-sensitive volume (Linux) `Trips` and `trips` may be two folders; elsewhere they are one, and its
    /// journals move whatever the case of their marks.
    @Test func aFolderThatDiffersOnlyInCaseKeepsItsMarks() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try folder.write("Trips/A/2026-12-29.md", "x")
            let isOneFolder = folder.exists("trips/A/2026-12-29.md")
            try folder.write("trips/B/2026-12-29.md", "x")
            try store.save(JournalSettings(path: "Trips/A"))
            try store.save(JournalSettings(path: "trips/B"))
            try store.moving(from: "Trips", to: "Travel") {}
            #expect(
                store.marks().journals.map(\.path)
                    == (isOneFolder ? ["Travel/A", "Travel/B"] : ["Travel/A", "trips/B"]))
        }
    }

    /// A mark in another case whose folder is not there under that name means the folder that moves.
    @Test func aMarkInAnotherCaseMovesWithItsFolder() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try folder.write("Trips/B/2026-12-29.md", "x")
            try store.save(JournalSettings(path: "trips/B"))
            try store.moving(from: "Trips", to: "Travel") {}
            #expect(store.marks().journals.map(\.path) == ["Travel/B"])
        }
    }

    /// Both marks are written to one new path; the state before the first of them comes back.
    @Test func aFailedMoveOfMarksThatDifferOnlyInCaseLeavesNoneBehind() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try folder.write("Trips/A/2026-12-29.md", "x")
            try store.save(JournalSettings(path: "Trips/A"))
            try store.save(JournalSettings(path: "trips/A"))
            #expect(throws: Failure.self) { try store.moving(from: "Trips", to: "Travel") { throw Failure() } }
            #expect(store.marks().journals.map(\.path) == ["Trips/A", "trips/A"])
        }
    }

    /// A folder that an agent deleted leaves its mark; the journal that comes to its place keeps its own settings (#1481).
    @Test(arguments: [("Trips", "diary", "Diary"), ("Trips/A", "Life/a", "life/A")])
    func aMovedJournalReplacesTheMarkOfADeletedOneInAnotherCase(from: String, to: String, left: String) throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try folder.write(from + "/2026-12-29.md", "x")
            try store.save(JournalSettings(path: from, lockAfter: 0))
            try store.save(JournalSettings(path: left, lockAfter: 300, agents: true))
            let duringMove = try store.moving(from: from, to: to) { store.settings(of: to) }
            let expected = JournalSettings(path: to, lockAfter: 0)
            #expect(duringMove == expected)
            #expect(store.marks().journals == [expected])

            // Back again, but the move fails: the mark without its folder is there as before.
            try store.save(JournalSettings(path: left, lockAfter: 300, agents: true))
            try store.remove(to)
            try store.save(JournalSettings(path: from, lockAfter: 0))
            try folder.write(file(left), #"{"version":1,"path":"\#(left)","lockAfter":300,"color":"red"}"#)
            let before = store.marks()
            #expect(throws: Failure.self) { try store.moving(from: from, to: to) { throw Failure() } }
            #expect(store.marks() == before && before.journals.count == 2)
            #expect(try text(folder, left).contains("color"))
        }
    }

    @Test func nothingIsMovedWhenTheMarksCannotFollow() throws {
        try withVault { vault, folder in
            let store = JournalStore(vault: vault)
            try store.save(JournalSettings(path: "Trip"))
            try store.save(JournalSettings(path: "Diary"))
            var moved = false
            #expect(throws: JournalMoveError.nested) {
                try store.moving(from: "Trip", to: "Diary/Trip") { moved = true }
            }
            try folder.write(file("Other"), "damaged")
            #expect(throws: JournalMoveError.marksNotMovable) {
                try store.moving(from: "Trip", to: "Trip2") { moved = true }
            }
            #expect(!moved)
            #expect(store.marks().journals.map(\.path) == ["Diary", "Trip"])
        }
    }

    @Test func twoChangesOfOneMarkMergeIntoTheMoreCarefulOne() throws {
        let ours = Data(
            #"{"version":1,"path":"Trip","lockAfter":300,"agents":true,"recordPlace":true,"a":1}"#.utf8)
        let theirs = Data(
            #"{"version":1,"path":"Trip","lockAfter":60,"agents":true,"suggestions":false,"b":2}"#.utf8)
        let merged = try #require(JournalStore.merged(ours, theirs))
        let object = try #require(try JSONSerialization.jsonObject(with: merged) as? [String: Any])
        #expect(object["lockAfter"] as? Int == 60)
        #expect(object["agents"] as? Bool == true)
        #expect(object["recordPlace"] as? Bool == false)
        #expect(object["suggestions"] as? Bool == false)
        #expect(object["a"] as? Int == 1 && object["b"] as? Int == 2)
        #expect(JournalStore.merged(theirs, ours) == merged)
        #expect(JournalStore.merged(ours, Data("not json".utf8)) == nil)
    }
}
