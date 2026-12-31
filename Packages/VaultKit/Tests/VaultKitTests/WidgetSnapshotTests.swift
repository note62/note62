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

private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
    prague.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)) ?? .distantPast
}

private func item(_ text: String, _ day: String, time: String? = nil, path: String = "A.md") -> WidgetSnapshot.Item {
    WidgetSnapshot.Item(id: text, text: text, day: day, time: time, path: path)
}

private func snapshot(_ items: [WidgetSnapshot.Item], earlier: Int, days: [String: Int]) -> WidgetSnapshot {
    WidgetSnapshot(
        vaultID: UUID(), written: "2026-12-11", through: "2026-12-18", items: items, earlier: earlier, days: days,
        light: colors, dark: colors)
}

extension WidgetSnapshot {
    fileprivate func total(on day: String) -> Int {
        days.reduce(earlier) { $1.key <= day ? $0 + $1.value : $0 }
    }
}

@Suite struct WidgetSnapshotTests {
    private let base = snapshot(
        [
            item("late", "2026-12-01"), item("evening", "2026-12-11", time: "18:00"), item("today", "2026-12-11"),
            item("tomorrow", "2026-12-12", path: "B.md"),
        ], earlier: 4, days: ["2026-12-11": 2, "2026-12-12": 1])

    @Test func todayAndOverdueFollowTheClockAndTheDay() {
        let morning = base.today(at: date(11, 9), calendar: prague)
        #expect(morning.rows.map(\.item.text) == ["late", "evening", "today"])
        #expect(morning.rows.map(\.isOverdue) == [true, false, false])
        #expect(morning.total == 6)

        let night = base.today(at: date(11, 18), calendar: prague)
        #expect(night.rows.map(\.item.text) == ["late", "evening", "today"])
        #expect(night.rows.map(\.isOverdue) == [true, true, false])

        let next = base.today(at: date(12, 0), calendar: prague)
        #expect(next.rows.map(\.item.text) == ["late", "evening", "today", "tomorrow"])
        #expect(next.rows.map(\.isOverdue) == [true, true, true, false])
        #expect(next.total == 7)

        #expect(base.today(at: date(18, 23), calendar: prague).isOutdated == false)
        #expect(base.today(at: date(19, 0), calendar: prague).isOutdated)
    }

    @Test func theTimelineHasTheDueTimeAndEveryMidnight() {
        let dates = base.changes(after: date(11, 9), calendar: prague)
        #expect(dates == [date(11, 9), date(11, 18)] + (12...19).map { date($0, 0) })
        // A due time closer than five minutes to the entry before comes a little later.
        #expect(base.changes(after: date(11, 17, 58), calendar: prague).dropFirst().first == date(11, 18, 3))
    }

    @Test func theDueTimesOfTheComingDaysAreInTheTimeline() {
        var copy = base
        copy.items.append(item("noon", "2026-12-13", time: "12:00"))
        let dates = copy.changes(after: date(11, 9), calendar: prague)
        #expect(dates.contains(date(13, 12)))
        #expect(copy.today(at: date(13, 12), calendar: prague).rows.first { $0.id == "noon" }?.isOverdue == true)
    }

    @Test func aDueTimeInTheRepeatedHourIsStillAhead() {
        var copy = base
        copy.through = "2026-10-25"
        copy.items = [item("night", "2026-10-25", time: "02:30")]
        // The second 02:10 of the night the clocks go back: one hour after the first one.
        let now = date(25, 2, 10, month: 10).addingTimeInterval(
            prague.timeZone.secondsFromGMT(for: date(25, 2, 10, month: 10)) == 7200 ? 3600 : 0)
        let dates = copy.changes(after: now, calendar: prague)
        #expect(dates.count == 3)
        #expect(dates.dropFirst().first == now.addingTimeInterval(20 * 60))
    }

    @Test func theTimelineFollowsTheClocksGoingBack() {
        var copy = base
        copy.through = "2026-10-25"
        copy.items = [item("night", "2026-10-25", time: "02:30")]
        let now = date(25, 1, 30, month: 10)
        let dates = copy.changes(after: now, calendar: prague)
        let minutes = dates.dropLast().map { Int($0.timeIntervalSince(now)) / 60 }
        // The first 02:30, the clocks going back to 02:00 and the second 02:30.
        #expect(minutes == [0, 60, 90, 120])
        let overdue = dates.dropLast().map { copy.today(at: $0, calendar: prague).rows.first?.isOverdue }
        #expect(overdue == [false, true, false, true])
        // Asked after the first 02:30, before the clocks go back.
        let later = copy.changes(after: now.addingTimeInterval(70 * 60), calendar: prague)
        #expect(later.dropLast().map { Int($0.timeIntervalSince(now)) / 60 } == [70, 90, 120])
    }

    @Test func aLockedNoteTakesItsUnlistedTasksOutOfTheNumbers() {
        var copy = base
        copy.earlier = 6
        copy.days["2026-12-11"] = 5
        copy.unlisted = [.init(path: "C.md", note: "c", days: [WidgetSnapshot.earlierKey: 2, "2026-12-11": 3])]
        #expect(copy.removing(paths: ["Renamed.md"], notes: ["c"]).earlier == 4)
        let left = copy.removing(paths: ["C.md"])
        #expect(left.earlier == 4)
        #expect(left.days["2026-12-11"] == 2)
        #expect(left.unlisted.isEmpty)
    }

    @Test func theNightOfTheClockChangeHasOneEntryPerDay() {
        var copy = base
        copy.through = "2026-10-26"
        let dates = copy.changes(after: date(24, 12, month: 10), calendar: prague)
        #expect(dates == [date(24, 12, month: 10)] + (25...27).map { date($0, 0, month: 10) })
    }

    @Test func aMovedNoteAndFolderKeepTheirTasks() {
        var copy = base
        copy.items[0].path = "Folder/C.md"
        copy.unlisted = [.init(path: "Folder/D.md", days: ["2026-12-11": 1])]
        let moved = copy.moving([(from: "Folder", to: "New"), (from: "B.md", to: "E.md")])
        #expect(moved.items.map(\.path) == ["New/C.md", "A.md", "A.md", "E.md"])
        #expect(moved.unlisted.map(\.path) == ["New/D.md"])
        #expect(moved.total(on: "2026-12-11") == copy.total(on: "2026-12-11"))
    }

    @Test func aFolderMoveFindsANameThatStartsWithACombiningMark() {
        var copy = base
        copy.items[0].path = "Folder/\u{0301}A.md"
        #expect(copy.moving([(from: "Folder", to: "New")]).items[0].path == "New/\u{0301}A.md")
    }

    @Test func aLockedNoteLeavesWithItsCounts() {
        let left = base.removing(paths: ["A.md"])
        #expect(left.items.map(\.text) == ["tomorrow"])
        #expect(left.earlier == 3)
        #expect(left.days == ["2026-12-11": 0, "2026-12-12": 1])
    }

    /// The app and its widgets are updated together, but a file of the version before may still lie there.
    @Test func colorsWithoutThePairOfAnOverdueDateAreRead() throws {
        var themed = colors
        themed.overdueChip = .init(fill: "#FFC98F", label: "#12302D")
        let data = try JSONEncoder().encode(themed)
        #expect(try JSONDecoder().decode(WidgetSnapshot.Colors.self, from: data) == themed)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["overdueChip"] = nil
        let older = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(WidgetSnapshot.Colors.self, from: older) == colors)
    }

    @Test func theFileComesBackAndGoesAway() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "widget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(WidgetSnapshot.read(in: folder) == nil)
        try base.write(in: folder)
        #expect(WidgetSnapshot.read(in: folder) == base)
        WidgetSnapshot.remove(in: folder)
        #expect(WidgetSnapshot.read(in: folder) == nil)
    }
}
