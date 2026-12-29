import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// Removing a day of a habit asks first (#1433): the line may carry a text of the user.
@MainActor
@Suite struct HabitRemovalTests {
    private func today() throws -> TaskDate {
        try #require(TaskDate(Date(), in: .current))
    }

    private func note(_ day: TaskDate, text: String = "bike, 40 min") -> String {
        "---\nhabit: every day\n---\n## !record\n- \(day) \(text)\n"
    }

    @Test func oneClickOnACheckedDayWithATextChangesNothing() async throws {
        let folder = try TempFolder()
        let day = try today()
        try folder.write("Ride.md", note(day))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })

        let model = HabitDetailModel(session: session, path: "Ride.md")
        model.toggle(day)
        #expect(try session.vault.readNote(at: "Ride.md") == note(day))
        #expect(model.removal?.name == "Ride")
        #expect(model.removal?.day == day)
        #expect(model.removal?.text == "bike, 40 min")
        #expect(session.habits.first?.days == [day], "the box stays checked, also after Cancel")
    }

    @Test func theConfirmationRemovesTheLineAndACheckIsNotAsked() async throws {
        let folder = try TempFolder()
        let day = try today()
        try folder.write("Ride.md", note(day))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })

        let removal = try #require(session.toggleHabit(atPath: "Ride.md", checked: false))
        #expect(session.removeHabitDay(removal))
        #expect(try session.vault.readNote(at: "Ride.md") == "---\nhabit: every day\n---\n## !record\n")
        #expect(session.toggleHabit(atPath: "Ride.md", checked: true) == nil)
        #expect(session.habits.first?.days == [day])
    }

    @Test func anEntryChangedAfterTheQuestionIsKept() async throws {
        let folder = try TempFolder()
        let day = try today()
        try folder.write("Ride.md", note(day))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })

        let removal = try #require(session.toggleHabit(atPath: "Ride.md", checked: false))
        try folder.write("Ride.md", note(day, text: "bike, 60 min"))
        #expect(!session.removeHabitDay(removal))
        #expect(session.habitFailure == .stale)
        #expect(try session.vault.readNote(at: "Ride.md") == note(day, text: "bike, 60 min"))
    }

    @Test func aDayWithoutATextIsAskedAboutToo() async throws {
        let folder = try TempFolder()
        let day = try today()
        try folder.write("Ride.md", note(day, text: ""))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.habits.count == 1 })

        let removal = try #require(session.toggleHabit(atPath: "Ride.md", checked: false))
        #expect(removal.text.isEmpty)
        #expect(try session.vault.readNote(at: "Ride.md") == note(day, text: ""))
    }
}
