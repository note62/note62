import Foundation
import LockKit
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// Checking a habit from Shortcuts and Siri (docs/10).
@MainActor
@Suite struct IntentHabitsTests {
    private func note(_ record: String = "") -> String { "---\nhabit: every day\n---\n\n## !record\n\(record)" }

    private func id(_ session: VaultSession, _ path: String) -> IntentNoteID {
        .path(vault: session.vault.id, path: path)
    }

    private func entries(_ session: VaultSession, _ path: String) throws -> [HabitEntry] {
        HabitRecord(note: try session.vault.readNote(at: path)).entries
    }

    @Test func onlyOpenHabitsAreOfferedByName() async throws {
        let folder = try TempFolder()
        for path in ["Run.md", "Sub/Read.md", "Private/Pray.md", "Away/Out.md"] { try folder.write(path, note()) }
        try folder.write("Plain.md", "# Run\n")
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let excluding = SpotlightSettings(excludedFolders: ["Away"])
        let all = await session.intentHabits(settings: excluding)
        #expect(all.map(\.title) == ["Read", "Run"])
        #expect(await session.intentHabits(matching: "ru", settings: excluding).map(\.title) == ["Run"])
        let ids = all.map(\.id) + ["Private/Pray.md", "Away/Out.md", "Plain.md"].map { id(session, $0) }
        #expect(await session.intentHabits(with: ids, settings: excluding).map(\.title) == ["Read", "Run"])
        for path in ["Private/Pray.md", "Away/Out.md", "Plain.md"] {
            await #expect(throws: NoteIntentFailure.noteGone) {
                try await session.intentCheckHabit(id(session, path), settings: excluding)
            }
        }
    }

    @Test func aDayIsCheckedOnceWithItsValue() async throws {
        let folder = try TempFolder()
        try folder.write("Run.md", note("- 2026-01-02 30 min\n"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let run = id(session, "Run.md")
        let today = try #require(session.habitToday)
        #expect(try await session.intentHabitTakesValue(run))
        #expect(try await session.intentCheckHabit(run, value: " 40\nmin ") == "Run")
        #expect(try entries(session, "Run.md").first { $0.date == today }?.note == "40 min")
        #expect(try await !session.intentHabitTakesValue(run))
        // The same again changes nothing, another value is not dropped in silence.
        try await session.intentCheckHabit(run, value: "40 min")
        try await session.intentCheckHabit(run)
        await #expect(throws: NoteIntentFailure.habitHasRecord) {
            try await session.intentCheckHabit(run, value: "50 min")
        }
        #expect(try entries(session, "Run.md").count == 2)
    }

    @Test func aHabitWithoutTextsDoesNotAskAndADayToComeIsRefused() async throws {
        let folder = try TempFolder()
        try folder.write("Read.md", note("- 2026-01-02\n"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let read = id(session, "Read.md")
        #expect(try await !session.intentHabitTakesValue(read))
        let tomorrow = try #require(session.habitToday?.adding(days: 1))
        await #expect(throws: NoteIntentFailure.failed) { try await session.intentCheckHabit(read, on: tomorrow) }
        let earlier = try #require(TaskDate("2026-01-03"))
        try await session.intentCheckHabit(read, on: earlier)
        #expect(try entries(session, "Read.md").map(\.date).contains(earlier))
        #expect(session.habitFailure == nil)
    }

    @Test func anOpenHabitKeepsWhatIsTypedAndIsSaved() async throws {
        let folder = try TempFolder()
        try folder.write("Run.md", note())
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("Run.md")
        #expect(await eventually { session.openNote?.path == "Run.md" })
        let open = try #require(session.openNote)
        let typed = open.editor.text.replacingOccurrences(of: "## !record", with: "typed\n\n## !record")
        open.editor.applyTextChange(to: typed)
        try await session.intentCheckHabit(id(session, "Run.md"))
        let text = try session.vault.readNote(at: "Run.md")
        #expect(text.contains("typed") && HabitRecord(note: text).days.count == 1 && !open.isDirty)
    }
}
