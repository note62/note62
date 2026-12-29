import Foundation
import LockKit
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// The lists Shortcuts and Siri get (docs/10): Find Notes and Tasks for Today.
@MainActor
@Suite struct IntentListsTests {
    private let excluding = SpotlightSettings(excludedFolders: ["Away"])
    private let utc = TimeZone(identifier: "UTC") ?? .current

    private func noon() throws -> Date { try #require(ISO8601DateFormatter().date(from: "2026-12-10T12:00:00Z")) }

    private func makeSession(_ text: String) async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        for path in ["Open/A.md", "Private/B.md", "Away/C.md"] { try folder.write(path, text) }
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        return (folder, try await makeIndexedSession(folder))
    }

    @Test func notesAreFoundByTheirTextWithoutTheClosedOnes() async throws {
        let (folder, session) = try await makeSession("# Trip\n\nTickets for the Alps\n")
        defer { session.stop() }
        try folder.write("Open/Other.md", "# Other\n")
        let found = try await session.intentFindNotes("alps tickets", limit: 10, settings: excluding)
        #expect(found.map(\.title) == ["Trip"] && found.map(\.folder) == ["Open"])
        #expect(try await session.intentFindNotes("nothing", limit: 10, settings: excluding).isEmpty)
        #expect(try await session.intentFindNotes("alps", limit: 1).count == 1)
        await #expect(throws: NoteIntentFailure.empty) { try await session.intentFindNotes(" ", limit: 10) }
    }

    @Test func tasksForTodayAreTheOpenOnesDueWithoutTheClosedNotes() async throws {
        let (folder, session) = try await makeSession(
            """
            # Plan

            - [ ] call @2026-12-10 9:30 #home !!!
            - [ ] late @2026-12-08
            - [ ] next @2026-12-11
            - [x] over @2026-12-10
            - [ ] some day

            """)
        defer { session.stop() }
        let tasks = try await session.intentTasksForToday(now: try noon(), timeZone: utc, settings: excluding)
        #expect(folder.exists("Private/B.md") && folder.exists("Away/C.md"))
        #expect(Set(tasks.map(\.text)) == ["call", "late"])
        #expect(Set(tasks.map(\.note.title)) == ["Plan"] && Set(tasks.map(\.note.folder)) == ["Open"])
        let call = try #require(tasks.first { $0.text == "call" })
        #expect(call.priority == .high && call.tags == ["home"])
        #expect(call.due == ISO8601DateFormatter().date(from: "2026-12-10T09:30:00Z"))
    }

    @Test func aNoteLockedAMomentAgoIsInNoList() async throws {
        let (folder, session) = try await makeSession("# Trip\n\n- [ ] call @2026-12-10\n")
        defer { session.stop() }
        #expect(try await session.intentFindNotes("trip", limit: 10, settings: excluding).count == 1)
        #expect(
            try await session.intentTasksForToday(now: try noon(), timeZone: utc, settings: excluding).count == 1)
        try folder.write("Open/A.md.n62lock", "x")
        #expect(try await session.intentFindNotes("trip", limit: 10, settings: excluding).isEmpty)
        #expect(
            try await session.intentTasksForToday(now: try noon(), timeZone: utc, settings: excluding).isEmpty)
    }

    @Test func aNoteLockedAMomentAgoDoesNotTakeThePlaceOfAnother() async throws {
        let (folder, session) = try await makeSession("# Trip\n\nTrip, a trip\n")
        defer { session.stop() }
        try folder.write("Open/Long.md", "# Notes\n\nOne trip among many other words of a longer text\n")
        #expect(
            await eventuallyQuery {
                (try? await session.intentFindNotes("trip", limit: 10, settings: excluding).count) == 2
            })
        #expect(try await session.intentFindNotes("trip", limit: 1, settings: excluding).map(\.title) == ["Trip"])
        try folder.write("Open/A.md.n62lock", "x")
        #expect(try await session.intentFindNotes("trip", limit: 1, settings: excluding).map(\.title) == ["Notes"])
    }

    /// An empty list would say that there is nothing to do.
    @Test func whileTheProtectionIsNotKnownTheListsSaySo() async throws {
        let (folder, session) = try await makeSession("# Trip\n")
        defer { session.stop() }
        try folder.write(".note62/locked-folders/.0123456789abcdef0123456789abcdef.json.icloud", "x")
        await #expect(throws: NoteIntentFailure.protectionUnclear) {
            try await session.intentFindNotes("trip", limit: 10)
        }
        await #expect(throws: NoteIntentFailure.protectionUnclear) { try await session.intentTasksForToday() }
    }
}
