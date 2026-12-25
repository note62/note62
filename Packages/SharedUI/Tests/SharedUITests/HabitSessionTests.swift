import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// The habits of a session (#1052): found through the index, checked in their notes.
@MainActor
@Suite struct HabitSessionTests {
    private func day(_ offset: Int) throws -> TaskDate {
        try #require(TaskDate(Date(), in: .current)?.adding(days: offset))
    }

    private func note(_ goal: String, _ days: [TaskDate] = []) -> String {
        "---\nhabit: \(goal)\n---\nText.\n\n## !record\n" + days.map { "- \($0)\n" }.joined()
    }

    private func text(_ session: VaultSession, _ path: String) throws -> String {
        try session.vault.readNote(at: path)
    }

    @Test func listsAHundredHabitsOfAVaultOfTenThousandNotes() async throws {
        let folder = try TempFolder()
        try await folder.writeMany(
            9_900, path: { "Notes/\($0 % 100)/Note \($0).md" },
            text: "---\ntags: [habit]\n---\nA habit: of speech.\n- [ ] a task\n")
        let yesterday = try day(-1)
        let goals = ["every day", "3x week", "10x month", "every mon,wed,fri", "often"]
        for number in 0..<100 {
            try folder.write("Habits/Habit \(number).md", note(goals[number % goals.count], [yesterday]))
        }
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually(timeout: 120) { session.habits.count == 100 })
        #expect(session.habits.prefix(3).map(\.name) == ["Habit 0", "Habit 1", "Habit 2"])
        #expect(session.habits.allSatisfy { $0.days == [yesterday] && !$0.status.isCheckedToday })
        #expect(session.habits.first { $0.name == "Habit 4" }?.status.state == .unreadableGoal)

        let order = session.habits.map(\.path)
        #expect(session.setHabit(atPath: "Habits/Habit 7.md", checked: true))
        #expect(session.habits.first { $0.name == "Habit 7" }?.status.isCheckedToday == true)
        #expect(session.habits.map(\.path) == order)
        #expect(!session.todaysHabits.contains { $0.name == "Habit 7" })
    }

    @Test func aCheckAddsOneLineAndUncheckingTakesItAway() async throws {
        let folder = try TempFolder()
        let before = note("every day", [try day(-1)])
        try folder.write("Read.md", before)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })

        #expect(session.setHabit(atPath: "Read.md", checked: true))
        #expect(try text(session, "Read.md") == note("every day", [try day(0), try day(-1)]))
        #expect(session.habits.first?.status.state == .done)
        #expect(session.setHabit(atPath: "Read.md", checked: true), "a second check changes nothing")
        #expect(session.setHabit(atPath: "Read.md", checked: false))
        #expect(try text(session, "Read.md") == before)

        #expect(session.setHabit(atPath: "Read.md", checked: true, on: try day(-2)))
        #expect(session.habits.first?.days == [try day(-1), try day(-2)])
        #expect(!session.setHabit(atPath: "Read.md", checked: true, on: try day(1)), "a day to come")
        #expect(try text(session, "Read.md") == note("every day", [try day(-1), try day(-2)]))
    }

    @Test func anOpenNoteIsCheckedInItsEditorAndKeepsWhatWasTyped() async throws {
        let folder = try TempFolder()
        try folder.write("Run.md", note("3x week"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("Run.md")
        #expect(await eventually { session.openNote?.path == "Run.md" })
        let editor = try #require(session.openNote?.editor)
        #expect(editor.applyTextChange(to: editor.text + "\nTyped, not saved yet.\n"))

        #expect(session.setHabit(atPath: "Run.md", checked: true))
        #expect(editor.text.contains("- \(try day(0))"))
        #expect(editor.text.contains("Typed, not saved yet."))
        #expect(session.habits.first?.status.isCheckedToday == true)
        #expect(await eventually { (try? text(session, "Run.md")) == editor.text })
    }

    @Test func theListFollowsChangesFromOutsideAndTheDay() async throws {
        let folder = try TempFolder()
        try folder.write("Water.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.first?.status.state == .urgent })

        try folder.write("Water.md", note("every day", [try day(0)]))
        try folder.write("Walk.md", note("1x week"))
        #expect(await eventually { session.habits.map(\.name) == ["Walk", "Water"] })
        #expect(await eventually { session.habits.last?.status.state == .done })

        session.now = { Date().addingTimeInterval(24 * 60 * 60) }
        session.dayDidChange()
        #expect(session.habits.last?.status.state == .urgent)

        try folder.write("Walk.md", "No habit any more.\n")
        #expect(await eventually { session.habits.map(\.name) == ["Water"] })
    }

    @Test func recordsAreParsedOffTheMainThread() async throws {
        let folder = try TempFolder()
        try folder.write("Read.md", note("every day"))
        try folder.write("Run.md", note("3x week"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 2 })
        session.open("Run.md")
        #expect(await eventually { session.openNote?.path == "Run.md" })
        let threads = ParseThreads()
        session.enrichmentJob.habits.willParse = { threads.record() }

        try folder.write("Read.md", note("every day", [try day(0)]))
        #expect(await eventually { session.habits.first?.status.isCheckedToday == true })
        #expect(threads.count >= 2)
        #expect(!threads.sawMain)
    }

    @Test func aDayThatChangesDuringAReadIsTheOneJudged() async throws {
        let folder = try TempFolder()
        try folder.write("Read.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })
        let clock = DayClock()
        session.now = { clock.now }
        session.enrichmentJob.habits.willParse = { clock.passMidnight() }

        try folder.write("Read.md", note("every day", [try day(0)]))
        #expect(await eventually { session.habits.first?.days.isEmpty == false })
        #expect(session.habits.first?.status.state == .urgent)
    }

    @Test func leftOutNotesAreNoHabits() async throws {
        let folder = try TempFolder()
        try folder.write("Kept.md", note("every day"))
        try folder.write("Archive/Old.md", note("every day"))
        try folder.write("Local.md", "---\nhabit: every day\ntask_scope: local\n---\n")
        try folder.write("Secret.md.n62lock", "not readable")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.map(\.name) == ["Kept", "Old"] })

        try session.vault.setFolderRole(.archive, to: "Archive")
        session.folderRolesDidChange()
        #expect(await eventually { session.habits.map(\.name) == ["Kept"] })
        #expect(!session.setHabit(atPath: "Secret.md.n62lock", checked: true))
        #expect(session.habitFailure == .unavailable)
    }

    @Test func aCheckTheRecordCannotTakeIsRefused() async throws {
        let folder = try TempFolder()
        let open = "---\nhabit: every day\n---\n```\nnever closed\n"
        try folder.write("Code.md", open)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })

        #expect(!session.setHabit(atPath: "Code.md", checked: true))
        #expect(session.habitFailure == .refused("The day could not be saved"))
        #expect(try text(session, "Code.md") == open)
    }

    @Test func nothingIsAddedToANoteThatIsNoHabitAnyMore() async throws {
        let folder = try TempFolder()
        try folder.write("Gym.md", note("every day"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })
        try folder.write("Gym.md", "Changed outside.\n")

        #expect(!session.setHabit(atPath: "Gym.md", checked: true))
        #expect(session.habitFailure == .stale)
        #expect(try text(session, "Gym.md") == "Changed outside.\n")
        session.dismissHabitFailure()
        #expect(session.habitFailure == nil)
    }
}

private final class ParseThreads: @unchecked Sendable {
    private let lock = NSLock()
    private var threads: [Bool] = []

    var count: Int { lock.withLock { threads.count } }
    var sawMain: Bool { lock.withLock { threads.contains(true) } }

    func record() {
        let main = Thread.isMainThread
        lock.withLock { threads.append(main) }
    }
}

/// Today, until ``passMidnight()``; tomorrow from then on.
private final class DayClock: @unchecked Sendable {
    private let lock = NSLock()
    private var passed = false

    var now: Date { lock.withLock { Date().addingTimeInterval(passed ? 24 * 60 * 60 : 0) } }

    func passMidnight() { lock.withLock { passed = true } }
}
