import EditorKit
import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// The strip above an open habit note (#1436).
@MainActor
@Suite struct HabitStripTests {
    private func today() throws -> TaskDate { try #require(TaskDate(Date(), in: .current)) }

    private func note(_ goal: String, _ days: [TaskDate] = []) -> String {
        "---\nhabit: \(goal)\n---\n## !record\n" + days.map { "- \($0)\n" }.joined()
    }

    private func model(_ session: VaultSession, _ path: String) async throws -> HabitStripModel {
        session.open(path)
        #expect(await eventually { session.openNote?.path == path })
        let model = HabitStripModel(session: session, note: try #require(session.openNote))
        await model.refresh()
        return model
    }

    @Test func theStripFollowsTheKeyAndTheGoalAndTheFileStaysAsItWas() async throws {
        let folder = try TempFolder()
        try folder.write("Run.md", "Just a note.\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try await model(session, "Run.md")
        #expect(model.habit == nil)
        let editor = model.note.editor

        #expect(editor.applyTextChange(to: note("3x week")))
        await model.refresh()
        #expect(model.habit?.goal == .perWeek(3), "at once, before the index knows")
        #expect(editor.applyTextChange(to: note("every day")))
        await model.refresh()
        #expect(model.habit?.goal == .daily)
        #expect(editor.applyTextChange(to: "Just a note.\n"))
        await model.refresh()
        #expect(model.habit == nil)
    }

    @Test func todayIsCheckedThroughTheStripAndRemovingItAsksFirst() async throws {
        let folder = try TempFolder()
        try folder.write("Run.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })
        let model = try await model(session, "Run.md")
        #expect(try String(contentsOf: folder.url.appending(path: "Run.md"), encoding: .utf8) == note("every day"))
        #expect(model.habit?.status.isCheckedToday == false)

        model.toggleToday()
        await model.refresh()
        #expect(model.habit?.status.isCheckedToday == true)
        #expect(model.removal == nil)
        #expect(model.note.editor.text.contains("- \(try today())"))

        model.toggleToday()
        #expect(model.removal?.day == (try today()))
        #expect(model.note.editor.text.contains("- \(try today())"), "only asked")
    }

    @Test func anUnreadableGoalHasItsStripWithTheHint() async throws {
        let folder = try TempFolder()
        try folder.write("Run.md", note("often"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try await model(session, "Run.md")
        let habit = try #require(model.habit)
        let english = Locale(identifier: "en_US")
        #expect(HabitDetailText.goalWords(habit, locale: english) == "“often”")
        #expect(HabitDetailText.stateWords(habit).hasPrefix("The goal cannot be read"))
    }

    @Test(arguments: ["Archive/Old.md", "Templates/New.md", "Local.md"])
    func aNoteThatIsNotCountedHasNoStrip(path: String) async throws {
        let folder = try TempFolder()
        let local = path == "Local.md" ? "task_scope: local\n" : ""
        try folder.write("Archive/Other.md", "Just a note.\n")
        try folder.write(path, "---\nhabit: every day\n\(local)---\n")
        try folder.write("Kept.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.archive, to: "Archive")
        session.folderRolesDidChange()
        #expect(await eventually { session.habits.map(\.name) == ["Kept"] })
        #expect(try await model(session, path).habit == nil)
        #expect(try await model(session, "Kept.md").habit != nil)
    }
}
