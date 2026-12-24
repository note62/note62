import Testing

@testable import TasksKit

@Suite struct TaskBadgeForecastTests {
    private func date(_ day: Int) -> TaskDate { TaskDate(year: 2026, month: 12, day: day)! }

    @Test func theNumberGrowsOnTheDaysTasksBecomeDue() {
        let days = TaskBadgeForecast.days(
            count: 2, upcoming: [date(15), date(12), date(15)], today: date(11), limit: 14)
        #expect(days == [TaskBadgeDay(date: date(12), count: 3), TaskBadgeDay(date: date(15), count: 5)])
    }

    @Test func theNearestDaysWithinTheLimit() {
        let days = TaskBadgeForecast.days(
            count: 0, upcoming: [date(14), date(12), date(13)], today: date(11), limit: 2)
        #expect(days == [TaskBadgeDay(date: date(12), count: 1), TaskBadgeDay(date: date(13), count: 2)])
    }

    @Test func tasksOfTodayAndEarlierAreInTheCountAlready() {
        #expect(TaskBadgeForecast.days(count: 3, upcoming: [date(10), date(11)], today: date(11), limit: 14).isEmpty)
        #expect(TaskBadgeForecast.days(count: 3, upcoming: [date(12)], today: date(11), limit: 0).isEmpty)
    }
}
