import IconKit
import Testing

@testable import SharedUI

/// A note that is a habit has its own icon (#1434).
@MainActor
@Suite struct HabitIconTests {
    private let habit = "---\nhabit: every day\n---\nText.\n"

    @Test func theIconFollowsTheKey() async throws {
        let folder = try TempFolder()
        try folder.write("Read.md", habit)
        try folder.write("Plain.md", "Text.\n")
        try folder.write("Archive/Old.md", habit)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.archive, to: "Archive")
        #expect(await eventually { session.noteIcon(.note, atPath: "Read.md") == .target })
        #expect(session.noteIcon(.note, atPath: "Plain.md") == .note)
        #expect(session.noteIcon(.note, atPath: "Archive/Old.md") == .note, "the archive holds no habits")
        #expect(session.noteIcon(.lock, atPath: "Read.md") == .lock)
        #expect(session.noteIcon(.agent, atPath: "Read.md") == .agent)

        try folder.write("Read.md", "Text.\n")
        try folder.write("Plain.md", habit)
        #expect(await eventually { session.noteIcon(.note, atPath: "Read.md") == .note })
        #expect(await eventually { session.noteIcon(.note, atPath: "Plain.md") == .target })
    }
}
