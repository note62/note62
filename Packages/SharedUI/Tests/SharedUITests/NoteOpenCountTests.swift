import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// `noteOpenCount` is what the default view mode follows: it counts notes the person opened, not a note that
/// kept its identity under a new path.
@MainActor
@Suite struct NoteOpenCountTests {
    private func opened(_ folder: TempFolder, _ path: String) async throws -> VaultSession {
        let session = try await makeIndexedSession(folder)
        session.open(path)
        #expect(await eventually { session.openNote?.path == path })
        return session
    }

    private func rename(_ session: VaultSession, _ path: String, to name: String) async throws {
        let model = try #require(session.renameModel(for: path))
        model.name = name
        await model.submit()
        if case .preview = model.phase { await model.confirm() }
    }

    @Test func openingNotesCountsEachOne() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        let first = session.noteOpenCount
        #expect(first > 0)
        session.open("A.md")
        #expect(session.noteOpenCount == first)
        session.open("B.md")
        #expect(session.noteOpenCount == first + 1)
    }

    @Test func renamingTheOpenNoteIsNotANewNote() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        let before = session.noteOpenCount
        try await rename(session, "A.md", to: "Renamed")
        #expect(await eventually { session.openNote?.path == "Renamed.md" })
        #expect(session.noteOpenCount == before)
    }

    @Test func renamingTheFolderOfTheOpenNoteIsNotANewNote() async throws {
        let folder = try TempFolder()
        try folder.write("Work/A.md", "# A\n")
        let session = try await opened(folder, "Work/A.md")
        defer { session.stop() }
        let before = session.noteOpenCount
        try await rename(session, "Work", to: "Jobs")
        #expect(await eventually { session.openNote?.path == "Jobs/A.md" })
        #expect(session.noteOpenCount == before)
    }

    @Test func movingTheOpenNoteIsNotANewNote() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Work/B.md", "# B\n")
        let session = try await opened(folder, "A.md")
        defer { session.stop() }
        let before = session.noteOpenCount
        let model = try #require(session.moveModel(for: "A.md", into: "Work"))
        await model.submit()
        if case .preview = model.phase { await model.confirm() }
        #expect(await eventually { session.openNote?.path == "Work/A.md" })
        #expect(session.noteOpenCount == before)
    }
}
