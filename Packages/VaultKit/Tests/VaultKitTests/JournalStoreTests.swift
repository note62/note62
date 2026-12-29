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
