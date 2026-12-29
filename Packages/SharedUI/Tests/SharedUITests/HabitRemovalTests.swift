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
    }
}
