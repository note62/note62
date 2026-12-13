import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A job started in a tab of the phone must not replace the note of the tab on screen when it is done.
@MainActor
@Suite struct OpenOwnerTests {
    @MainActor private final class Parked {
        var active = false
        var notes: [String] = []
        var owner: OpenOwner {
            OpenOwner(isActive: { [self] in active }, park: { [self] path, _ in notes.append(path) })
        }
    }

    @Test func aNewNoteOfATabThatIsNotOnScreenIsParkedNotOpened() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("A.md")
        let parked = Parked()
        let path = await OpenOwner.run(parked.owner) { await session.createNote(named: "New", in: "") }
        let created = try #require(path)
        #expect(session.openNotePath == "A.md")
        #expect(parked.notes == [created])
        #expect(session.root.item(at: created)?.kind == .note)
    }

    @Test func aNewNoteOfTheTabOnScreenIsOpened() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let parked = Parked()
        parked.active = true
        let path = await OpenOwner.run(parked.owner) { await session.createNote(named: "New", in: "") }
        let created = try #require(path)
        #expect(session.openNotePath == created)
        #expect(parked.notes.isEmpty)
    }

    @Test func withoutAnOwnerTheNoteIsOpenedAtOnce() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let path = await session.createNote(named: "New", in: "")
        let created = try #require(path)
        #expect(session.openNotePath == created)
    }

    @Test func theDailyNoteOfATabThatIsNotOnScreenIsParked() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("A.md")
        let parked = Parked()
        let daily = await OpenOwner.run(parked.owner) { await session.openDailyNote() }
        let path = try #require(daily)
        #expect(session.openNotePath == "A.md")
        #expect(parked.notes == [path])
    }

    @Test func anOwnerDoesNotLeakIntoWhatRunsAfterwards() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let parked = Parked()
        await OpenOwner.run(parked.owner) {}
        session.open("A.md")
        #expect(session.openNotePath == "A.md")
        #expect(parked.notes.isEmpty)
    }
}
