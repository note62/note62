import Foundation
import Testing

@testable import TasksKit

@Suite struct TaskRecurrenceEditTests {
    @Test func tokenIsWrittenInTheGrammar() {
        #expect(TaskRecurrence.interval(count: 1, unit: .week).token == "every week")
        #expect(TaskRecurrence.interval(count: 2, unit: .month).token == "every 2 months")
        #expect(TaskRecurrence.weekdays([.mon, .thu]).token == "every mon,thu")
    }

    @Test func tokenParsesBackToTheSameRecurrence() throws {
        for recurrence in [
            TaskRecurrence.interval(count: 1, unit: .day), .interval(count: 3, unit: .year), .weekdays([.sat, .sun]),
        ] {
            let item = try #require(TaskItem.parse(line: "- [ ] a \(recurrence.token)"))
            #expect(item.recurrence == recurrence)
        }
    }

    @Test func recurrenceIsAddedAtTheEnd() throws {
        var item = try #require(TaskItem.parse(line: "- [ ] call @2026-12-11 !! ^id"))
        item.setRecurrence(.interval(count: 1, unit: .week))
        #expect(item.source == "- [ ] call @2026-12-11 !! every week ^id")
    }

    @Test func recurrenceIsReplacedAndRemoved() throws {
        var item = try #require(TaskItem.parse(line: "- [ ] a every week @2026-12-11"))
        item.setRecurrence(.interval(count: 2, unit: .week))
        #expect(item.source == "- [ ] a every 2 weeks @2026-12-11")
        item.setRecurrence(nil)
        #expect(item.source == "- [ ] a @2026-12-11")
        #expect(item.recurrence == nil)
    }

    @Test func theRangeOfTheTokenIsInUTF16() throws {
        let item = try #require(TaskItem.parse(line: "- [ ] 😀 a @2026-12-24 every 2 weeks on mon 3x #x"))
        let range = try #require(item.recurrenceSourceRange)
        #expect((item.source as NSString).substring(with: range) == "every 2 weeks on mon 3x")
        #expect(TaskItem.parse(line: "- [ ] a #x")?.recurrenceSourceRange == nil)
    }
}
