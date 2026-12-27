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
        #expect(lock?.next == today.rows.first)
        #expect(lock?.next?.item.text == "late")
        #expect(base.lockScreen(at: date(12, 9), calendar: prague, checked: [])?.total == 3)
    }

    @Test func aTaskCheckedInAWidgetIsNoLongerCountedNorNext() {
        let one = base.lockScreen(at: date(11, 9), calendar: prague, checked: base.waiting([check("late")]))
        #expect(one?.total == 1)
        #expect(one?.next?.item.text == "today")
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
