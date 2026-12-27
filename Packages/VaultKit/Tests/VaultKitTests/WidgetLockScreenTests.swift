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

private func item(_ text: String, _ day: String, time: String? = nil) -> WidgetSnapshot.Item {
    WidgetSnapshot.Item(id: text, text: text, day: day, time: time, path: "A.md", source: "- [ ] \(text)")
}

private let base = WidgetSnapshot(
    vaultID: UUID(), written: "2026-12-11", through: "2026-12-12",
    items: [item("today", "2026-12-11"), item("late", "2026-12-01"), item("tomorrow", "2026-12-12")], earlier: 1,
    days: ["2026-12-11": 1, "2026-12-12": 1], light: colors, dark: colors)

private func check(_ id: String) -> TaskCheck {
    TaskCheck(vaultID: base.vaultID, path: "A.md", note: nil, line: 0, source: "- [ ] \(id)", tapped: date(11, 8))
}

@Suite struct WidgetLockScreenTests {
    @Test func itCountsAndListsAsTheWidgetToday() {
        let lock = base.lockScreen(at: date(11, 9), calendar: prague, checked: [])
        let today = base.today(at: date(11, 9), calendar: prague)
        #expect(lock?.total == today.total)
        #expect(lock?.total == 2)
        #expect(lock?.next?.item.text == "today")
        #expect(base.lockScreen(at: date(12, 9), calendar: prague, checked: [])?.total == 3)
    }

    /// The owner's order: a time ahead, then no time, then an earlier day, and a passed time of today last.
    @Test func theNextTaskGoesByTime() {
        var snapshot = base
        snapshot.items = [
            item("late", "2026-12-01"), item("passed", "2026-12-11", time: "08:00"),
            item("evening", "2026-12-11", time: "18:00"), item("untimed", "2026-12-11"),
            item("noon", "2026-12-11", time: "12:00"),
        ]
        func next(_ hour: Int, without done: [String] = []) -> String? {
            snapshot.lockScreen(at: date(11, hour), calendar: prague, checked: Set(done))?.next?.item.text
        }
        #expect(next(9) == "noon")
        // At its time the task is no longer ahead.
        #expect(next(12) == "evening")
        #expect(next(18) == "untimed")
        #expect(next(9, without: ["noon", "evening"]) == "untimed")
        #expect(next(19, without: ["untimed"]) == "late")
        #expect(next(19, without: ["untimed", "late"]) == "passed")
        // The widget changes by itself: the timeline has an entry at every one of these times.
        let changes = snapshot.changes(after: date(11, 9), calendar: prague)
        for hour in [12, 18] { #expect(changes.contains(date(11, hour))) }
    }

    @Test func aTaskCheckedInAWidgetIsNoLongerCountedNorNext() {
        let one = base.lockScreen(at: date(11, 9), calendar: prague, checked: base.waiting([check("today")]))
        #expect(one?.total == 1)
        #expect(one?.next?.item.text == "late")
        let all = base.waiting([check("late"), check("today")])
        let both = base.lockScreen(at: date(11, 9), calendar: prague, checked: all)
        #expect(both?.total == 0)
        #expect(both?.next == nil)
    }

    @Test func aDayTheSnapshotDoesNotReachHasNothingToShow() {
        #expect(base.lockScreen(at: date(13, 0), calendar: prague, checked: []) == nil)
    }

    @Test func aLockedNoteLeavesTheLockScreen() {
        let gone = base.removing(paths: ["A.md"])
        #expect(gone.lockScreen(at: date(11, 9), calendar: prague, checked: [])?.next == nil)
    }
}
