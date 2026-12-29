import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// New Habit… of the menu for a new note (#1428).
@MainActor
@Suite("New habit")
struct NewHabitTests {
    nonisolated private static func drafts() -> [HabitDraft] {
        var days = HabitDraft()
        days.frequency = .weekdays
        days.weekdays = [.fri, .mon, .wed]
        var drafts = [HabitDraft(), days]
        for frequency in [HabitDraft.Frequency.weekly, .perWeek, .perMonth] {
            var draft = HabitDraft()
            draft.frequency = frequency
            drafts.append(draft)
        }
        var once = HabitDraft()
        once.frequency = .perWeek
        once.timesPerWeek = 1
        drafts.append(once)
        return drafts
    }

    @Test("The note of every kind of goal is read back as the same goal", arguments: drafts())
    func roundTrip(draft: HabitDraft) throws {
        let text = try #require(draft.noteText)
        #expect(HabitGoal.of(note: text) == draft.goal)
    }

    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            autosaveDelay: .milliseconds(60), workspaceStore: nil, dayNotifications: NotificationCenter())
        await session.start()
        return session
    }

    @Test("The new habit is written, listed and never replaces a note")
    func createAndTakenName() async throws {
        let folder = try TempFolder()
        try folder.write("Habits/Read.md", "# Read\n")
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.newItemModel(.habit, in: "Habits")
        model.name = "Read"
        #expect(model.error == .exists)
        #expect(!model.canCreate)
        model.name = " "
        #expect(model.error == .empty)
        #expect(!model.canCreate)
        model.name = "Water the plants"
        let path = await model.create()
        #expect(path == "Habits/Water the plants.md")
        #expect(session.habits.map(\.path) == ["Habits/Water the plants.md"])
        #expect(session.habits.first?.goal == .daily)
        #expect(try session.vault.readNote(at: "Habits/Read.md") == "# Read\n")
    }

    @Test("A folder whose notes are no habits makes none and says why")
    func excludedFolders() async throws {
        let folder = try TempFolder()
        for name in ["Templates/A.md", "Old/A.md", "Lists/Sub/A.md", "Habits/A.md"] {
            try folder.write(name, "# A\n")
        }
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.archive, to: "Old")
        try session.setLocalTasks("Lists", enabled: true)
        #expect(session.habitRefusal(inFolder: "Templates") == .templates)
        #expect(session.habitRefusal(inFolder: "Old") == .archive)
        #expect(session.habitRefusal(inFolder: "Lists/Sub") == .localTasks)
        #expect(session.habitRefusal(inFolder: "Habits") == nil)
        #expect(session.habitRefusal(inFolder: "") == nil)
        let model = session.newItemModel(.habit, in: "Old")
        model.name = "Run"
        #expect(!model.canCreate)
        #expect(model.messages == [HabitFolderRefusal.archive.message])
        #expect(await model.create() == nil)
        #expect(session.root.item(at: "Old/Run.md") == nil)
    }

    @Test("A protected folder takes no habit")
    func protectedFolder() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        #expect(session.habitRefusal(inFolder: "Private") == .protected)
    }

    @Test("Chosen days without a day are no goal")
    func noDay() {
        var draft = HabitDraft()
        draft.frequency = .weekdays
        #expect(draft.goal == nil)
        #expect(draft.noteText == nil)
    }
}
