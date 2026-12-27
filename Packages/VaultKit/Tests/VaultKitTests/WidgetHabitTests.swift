import Foundation
import Testing

@testable import VaultKit

private let colors = WidgetSnapshot.Colors(
    background: "#FFFFFF", text: "#000000", muted: "#666666", faint: "#999999", accent: "#3366FF",
    overdue: "#B2382A", priority: "#AA5500")

private var prague: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Prague") ?? .gmt
    return calendar
}

private func date(_ day: Int, _ hour: Int) -> Date {
    prague.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour)) ?? .distantPast
}

private func state(
    _ mark: WidgetSnapshot.Habit.Mark = .open, planned: Bool = true, checked: Bool = false
) -> WidgetSnapshot.Habit.Day {
    WidgetSnapshot.Habit.Day(mark: mark, detail: "every day", state: "", isPlanned: planned, isChecked: checked)
}

private func habit(_ name: String, _ days: [String: WidgetSnapshot.Habit.Day]) -> WidgetSnapshot.Habit {
    WidgetSnapshot.Habit(path: "\(name).md", note: "id-\(name)", name: name, days: days)
}

private func snapshot(_ habits: [WidgetSnapshot.Habit]) -> WidgetSnapshot {
    WidgetSnapshot(
        vaultID: UUID(), written: "2026-12-11", through: "2026-12-12", items: [], earlier: 0, days: [:],
        light: colors, dark: colors, habits: habits)
}

@Suite struct WidgetHabitTests {
    private let base = snapshot([
        habit("Read", ["2026-12-11": state(.urgent), "2026-12-12": state()]),
        habit("Run", ["2026-12-11": state(.done, checked: true), "2026-12-12": state(.done)]),
        habit("Swim", ["2026-12-11": state(planned: false), "2026-12-12": state()]),
        habit("Walk", ["2026-12-11": state(.done, planned: false, checked: true), "2026-12-12": state()]),
    ])

    /// Every habit planned today, the checked and met ones too.
    @Test func theHabitsPlannedOnTheDayAreListed() {
        #expect(base.habitRows(at: date(11, 9), calendar: prague)?.map(\.habit.name) == ["Read", "Run"])
        #expect(base.habitRows(at: date(12, 9), calendar: prague)?.count == 4)
    }

    @Test func aDayTheSnapshotDoesNotKnowIsOutdated() {
        #expect(base.habitRows(at: date(13, 0), calendar: prague) == nil)
        #expect(base.habitRows(at: date(10, 9), calendar: prague) == nil)
    }

    @Test func aTapLeavesACheckOfTheDayItWasMadeOn() throws {
        let check = try #require(
            base.habitCheck(of: "Read.md", note: "id-Read", vault: base.vaultID, now: date(11, 23), calendar: prague))
        #expect(check.day == "2026-12-11")
        #expect(check.path == "Read.md")
        #expect(check.note == "id-Read")
        #expect(check.tapped == date(11, 23))
    }

    @Test func thereIsNoCheckForACheckedUnknownOrForeignHabit() {
        let now = date(11, 9)
        #expect(base.habitCheck(of: "Run.md", note: "id-Run", vault: base.vaultID, now: now, calendar: prague) == nil)
        #expect(base.habitCheck(of: "Gone.md", note: nil, vault: base.vaultID, now: now, calendar: prague) == nil)
        #expect(base.habitCheck(of: "Read.md", note: "id-Read", vault: UUID(), now: now, calendar: prague) == nil)
        let later = date(13, 9)
        let late = base.habitCheck(of: "Read.md", note: "id-Read", vault: base.vaultID, now: later, calendar: prague)
        #expect(late == nil)
    }

    /// Another habit may stand at the path by now: the box that was tapped showed the one with this ID.
    @Test func aHabitThatTookThePlaceOfTheShownOneIsNotChecked() {
        let now = date(11, 9)
        #expect(base.habitCheck(of: "Read.md", note: "id-old", vault: base.vaultID, now: now, calendar: prague) == nil)
        #expect(base.habitCheck(of: "Read.md", note: nil, vault: base.vaultID, now: now, calendar: prague) == nil)
    }

    @Test func aWaitingCheckMarksItsHabitOnItsDayOnly() throws {
        let check = try #require(
            base.habitCheck(of: "Read.md", note: "id-Read", vault: base.vaultID, now: date(11, 9), calendar: prague))
        #expect(base.waitingHabits([check], on: "2026-12-11") == ["Read.md"])
        #expect(base.waitingHabits([check], on: "2026-12-12").isEmpty)
        #expect(base.waiting([check]).isEmpty)
    }

    /// The record of the habit that was at the path before must not mark the one that is there now.
    @Test func aWaitingCheckOfAnotherHabitAtThePathMarksNothing() throws {
        var check = try #require(
            base.habitCheck(of: "Read.md", note: "id-Read", vault: base.vaultID, now: date(11, 9), calendar: prague))
        check.note = "id-old"
        #expect(base.waitingHabits([check], on: "2026-12-11").isEmpty)
    }

    /// The same for a task: another note at the path may have the same line at the same place.
    @Test(arguments: ["id-new", nil]) func aWaitingTaskCheckOfAnotherNoteAtThePathMarksNothing(other: String?) {
        let item = WidgetSnapshot.Item(
            id: "t", text: "call", day: "2026-12-11", path: "A.md", note: "id-old", line: 0, source: "- [ ] call")
        var found = snapshot([])
        found.items = [item]
        var check = TaskCheck(
            vaultID: found.vaultID, path: "A.md", note: "id-old", line: 0, source: "- [ ] call", tapped: date(11, 9))
        #expect(found.waiting([check]) == ["t"])
        check.note = other
        #expect(found.waiting([check]).isEmpty)
    }

    @Test func aSnapshotWrittenBeforeChecksStillReads() throws {
        let old = #"{"id":"a","text":"call","day":"2026-12-11","isInProgress":false,"path":"A.md"}"#
        let item = try JSONDecoder().decode(WidgetSnapshot.Item.self, from: Data(old.utf8))
        #expect(item.line == 0)
        #expect(item.source.isEmpty)
        #expect(item.text == "call")
    }

    @Test func aLockedNoteLeavesAndAMovedOneFollows() {
        #expect(base.removing(paths: ["Read.md"], notes: ["id-Run"]).habits?.map(\.name) == ["Swim", "Walk"])
        #expect(base.moving([(from: "Read.md", to: "In/Read.md")]).habits?.first?.path == "In/Read.md")
    }

    @Test func aRecordOfATaskFromBeforeStillReads() throws {
        let old = #"{"vaultID":"\#(UUID().uuidString)","path":"A.md","line":0,"source":"- [ ] a","tapped":0}"#
        let check = try TaskCheck.decoder().decode(TaskCheck.self, from: Data(old.utf8))
        #expect(check.day == nil)
    }
}
