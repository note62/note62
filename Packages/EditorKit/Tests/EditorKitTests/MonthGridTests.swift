import TasksKit
import Testing

@testable import EditorKit

private func date(_ year: Int, _ month: Int, _ day: Int) -> TaskDate { TaskDate(year: year, month: month, day: day)! }

@Suite struct MonthGridTests {
    @Test func weekdaysStartWhereAskedTo() {
        #expect(MonthGrid.weekdays(firstWeekday: 2).first == .mon)
        #expect(MonthGrid.weekdays(firstWeekday: 2).last == .sun)
        #expect(MonthGrid.weekdays(firstWeekday: 1).first == .sun)
    }

    @Test func december2026StartsOnTuesdayWithMondayFirst() {
        // 2026-12-01 is a Tuesday: the first row begins with 30 November.
        let weeks = MonthGrid.weeks(of: date(2026, 12, 11), firstWeekday: 2)
        #expect(weeks.count == 6)
        #expect(weeks.allSatisfy { $0.count == 7 })
        #expect(weeks[0][0].date == date(2026, 11, 30))
        #expect(weeks[0][0].inMonth == false)
        #expect(weeks[0][1].date == date(2026, 12, 1))
        #expect(weeks[0][1].inMonth)
        #expect(weeks[5][6].date == date(2027, 1, 10))
    }

    @Test func sundayFirstShiftsTheRows() {
        let weeks = MonthGrid.weeks(of: date(2026, 12, 1), firstWeekday: 1)
        #expect(weeks[0][0].date == date(2026, 11, 29))
        #expect(weeks[0][2].date == date(2026, 12, 1))
    }

    @Test func monthStartingOnTheFirstColumnHasNoLeadingDays() {
        // 2026-06-01 is a Monday.
        let weeks = MonthGrid.weeks(of: date(2026, 6, 15), firstWeekday: 2)
        #expect(weeks[0][0].date == date(2026, 6, 1))
        #expect(weeks[0][0].inMonth)
    }

    @Test func marksWeekendsAndCountsTheDaysOfTheMonth() {
        let days = MonthGrid.weeks(of: date(2026, 2, 3), firstWeekday: 2).flatMap { $0 }
        #expect(days.filter(\.inMonth).count == 28)
        #expect(days.filter(\.isWeekend).allSatisfy { $0.date.weekday == .sat || $0.date.weekday == .sun })
        #expect(days.filter(\.isWeekend).count == 12)
    }
}
