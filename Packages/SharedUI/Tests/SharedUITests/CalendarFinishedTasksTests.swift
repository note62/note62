import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

/// The calendar hides done and cancelled tasks until "Show Done" is on (docs/18).
@MainActor
struct CalendarFinishedTasksTests {
    private func openCalendar(defaults: UserDefaults) async throws -> (ViewPanelModel, TempFolder) {
        let folder = try TempFolder()
        try folder.write(
            "T/Plan.md",
            "# Plan\n\n- [ ] Otevřený @2026-12-12\n- [x] Hotový @2026-12-12\n- [-] Zrušený @2026-12-13\n- [ ] Bez termínu\n"
        )
        let session = try await makeIndexedSession(folder)
        session.now = { Date(timeIntervalSince1970: 1_796_904_000) }
        guard case .success(let definition) = ViewDefinition.parse(block: "type: calendar") else {
            throw ViewEditError.unknownLane("")
        }
        let model = ViewPanelModel(
            vault: session.vault, index: session.index, definition: definition, now: session.now, defaults: defaults)
        await model.reload()
        return (model, folder)
    }

    private func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "CalendarFinishedTasksTests-\(UUID().uuidString)")!
    }

    private func texts(_ calendar: CalendarModel) -> [String] {
        calendar.days.flatMap(\.entries).map(\.text) + calendar.undated.map(\.text)
    }

    @Test func finishedTasksAreHiddenByDefault() async throws {
        let (model, _) = try await openCalendar(defaults: isolatedDefaults())
        #expect(!model.showsFinishedTasks)
        let shown = try #require(model.displayedCalendar)
        let names = texts(shown)
        #expect(names.contains { $0.contains("Otevřený") })
        #expect(names.contains { $0.contains("Bez termínu") })
        #expect(!names.contains { $0.contains("Hotový") })
        #expect(!names.contains { $0.contains("Zrušený") })
    }

    @Test func switchOnShowsFinishedTasks() async throws {
        let (model, _) = try await openCalendar(defaults: isolatedDefaults())
        model.showsFinishedTasks = true
        let names = texts(try #require(model.displayedCalendar))
        #expect(names.contains { $0.contains("Hotový") })
        #expect(names.contains { $0.contains("Zrušený") })
    }

    @Test func choiceIsKeptForTheWholeApp() async throws {
        let defaults = isolatedDefaults()
        let (first, _) = try await openCalendar(defaults: defaults)
        first.showsFinishedTasks = true
        let (second, _) = try await openCalendar(defaults: defaults)
        #expect(second.showsFinishedTasks)
        second.showsFinishedTasks = false
        let (third, _) = try await openCalendar(defaults: defaults)
        #expect(!third.showsFinishedTasks)
    }
}
