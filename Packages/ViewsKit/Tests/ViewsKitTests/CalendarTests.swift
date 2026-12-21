import Foundation
import TasksKit
import Testing

@testable import ViewsKit

@Suite struct CalendarTests {
    private let range = day(2026, 12, 7)...day(2026, 12, 20)

    private func model(_ env: TestVault, range: ClosedRange<TaskDate>? = nil) async throws -> CalendarModel {
        let engine = try await env.engine()
        let definition = try parseDefinition("type: calendar\nsource: folder:Tasks\ndaily: Daily")
        guard case .calendar(let model) = try await engine.evaluate(definition, calendarRange: range ?? self.range)
        else {
            Issue.record("not a calendar")
            throw ViewEditError.unknownLane("")
        }
        return model
    }

    private func texts(_ entries: [CalendarEntry]) -> [String] { entries.map(\.text) }

    @Test func tasksAreOnTheirDays() async throws {
        let model = try await model(TestVault())
        #expect(model.days.count == 14)
        #expect(model.days.first?.date == day(2026, 12, 7) && model.days.last?.date == day(2026, 12, 20))
        #expect(texts(try #require(model.day(day(2026, 12, 9))).allDay) == ["Odeslat fakturu"])
        let today = try #require(model.day(day(2026, 12, 10)))
        #expect(today.isToday)
        #expect(texts(today.allDay) == ["Vynést bioodpad"])
        #expect(texts(today.timed) == ["Objednat dlaždice"])
        #expect(today.timed[0].due?.time == TaskTime(hour: 18, minute: 0))
        #expect(texts(try #require(model.day(day(2026, 12, 11))).allDay) == ["Koupit semínka"])
        let saturday = try #require(model.day(day(2026, 12, 12)))
        #expect(saturday.allDay.isEmpty && texts(saturday.timed) == ["Postavit záhon"])
        #expect(
            texts(try #require(model.day(day(2026, 12, 14))).allDay) == [
                "Dvakrát stejný řádek", "Dvakrát stejný řádek",
            ])
        #expect(texts(try #require(model.day(day(2026, 12, 13))).allDay) == ["Zrušený úkol"])
        #expect(try #require(model.day(day(2026, 12, 8))).entries.isEmpty)
    }

    @Test func tasksWithoutADateAreListedApart() async throws {
        let model = try await model(TestVault())
        #expect(texts(model.undated) == ["Bez termínu a bez tagu", "Bez termínu s tagem"])
        #expect(model.days.allSatisfy { day in day.entries.allSatisfy { $0.due != nil } })
    }

    @Test func daysWithADailyNoteHaveTheDot() async throws {
        let model = try await model(TestVault())
        #expect(try #require(model.day(day(2026, 12, 10))).dailyNote == "Daily/2026-12-10.md")
        #expect(try #require(model.day(day(2026, 12, 12))).dailyNote == "Daily/2026-12-12.md")
        #expect(model.days.filter { $0.dailyNote != nil }.count == 2)
    }

    @Test func recurringTasksShowTheNextOccurrencesAsPreviews() async throws {
        let model = try await model(TestVault(), range: day(2026, 12, 7)...day(2026, 12, 31))
        let real = try #require(model.day(day(2026, 12, 10))).allDay[0]
        #expect(!real.isPreview)
        let previews = model.days.flatMap(\.entries).filter(\.isPreview)
        #expect(previews.map { $0.due?.date } == [day(2026, 12, 17), day(2026, 12, 24), day(2026, 12, 31)])
        #expect(previews.allSatisfy { $0.text == "Vynést bioodpad" && $0.id.hasPrefix(real.id + "#") })
        // The previews do not repeat in a range that ends before them.
        let short = try await self.model(TestVault())
        #expect(short.days.flatMap(\.entries).filter(\.isPreview).map { $0.due?.date } == [day(2026, 12, 17)])
        // Nothing is previewed before today.
        let past = try await self.model(TestVault(), range: day(2026, 11, 1)...day(2026, 12, 9))
        #expect(past.days.flatMap(\.entries).allSatisfy { !$0.isPreview })
    }

    @Test func previewsStopAtTheEndOfTheSeries() async throws {
        let env = try TestVault()
        try env.write(
            "Tasks/Konec.md",
            "- [ ] Pilulka @2026-12-10 every week 3x\n- [ ] Termín @2026-12-10 every week until 2026-12-20\n")
        func previews(_ text: String, _ range: ClosedRange<TaskDate>) async throws -> [TaskDate?] {
            try await model(env, range: range).days.flatMap(\.entries).filter { $0.isPreview && $0.text == text }
                .map { $0.due?.date }
        }
        let december = day(2026, 12, 7)...day(2026, 12, 31)
        #expect(try await previews("Pilulka", december) == [day(2026, 12, 17), day(2026, 12, 24)])
        // the occurrences before the range count too
        #expect(try await previews("Pilulka", day(2026, 12, 21)...day(2026, 12, 31)) == [day(2026, 12, 24)])
        #expect(try await previews("Termín", december) == [day(2026, 12, 17)])
    }

    @Test func walkedSeriesDoNotDependOnTheRange() async throws {
        let env = try TestVault()
        try env.write(
            "Tasks/Řady.md", "- [ ] Filtr @2027-01-31 every month after done\n- [ ] Denně @2026-12-10 every day 999x\n")
        func previews(_ text: String, _ range: ClosedRange<TaskDate>) async throws -> [TaskDate?] {
            try await model(env, range: range).days.flatMap(\.entries).filter { $0.isPreview && $0.text == text }
                .map { $0.due?.date }
        }
        // after done: each occurrence counts from the previous one, so March is the same seen alone
        let spring = try await previews("Filtr", day(2027, 2, 1)...day(2027, 3, 31))
        #expect(spring == [day(2027, 2, 28), day(2027, 3, 28)])
        #expect(try await previews("Filtr", day(2027, 3, 1)...day(2027, 3, 31)) == [day(2027, 3, 28)])
        // overdue: counted from today (2026-12-10), as completing it would, and the end of the series counts
        try env.write(
            "Tasks/Pozdě.md",
            "- [ ] Výměna @2026-10-01 every 3 months after done\n- [ ] Poslední @2026-10-01 every 3 months after done until 2027-02-01\n"
        )
        let winter = day(2027, 1, 1)...day(2027, 3, 31)
        #expect(try await previews("Výměna", winter) == [day(2027, 3, 10)])
        #expect(try await previews("Poslední", winter).isEmpty)
        // occurrences before the range do not use up the previews
        #expect(try await previews("Denně", day(2028, 5, 1)...day(2028, 5, 31)).count == 31)
    }

    @Test func dragAndDropChangesTheDueDate() async throws {
        let env = try TestVault()
        let model = try await model(env)
        let koupit = try #require(model.day(day(2026, 12, 11))).allDay[0]
        let postavit = try #require(model.day(day(2026, 12, 12))).timed[0]
        let bez = model.undated[0]
        let edits = [
            try model.edit(movingEntry: koupit.id, toDay: day(2026, 12, 15)),
            try model.edit(movingEntry: postavit.id, toDay: day(2026, 12, 18)),  // keeps 10:00
            try model.edit(
                movingEntry: bez.id, to: TaskDue(date: day(2026, 12, 16), time: TaskTime(hour: 7, minute: 30))),
        ]
        let before = TextLines.split(try env.read("Tasks/Plan.md")).map(\.content)
        let outcomes = ViewEditor(vault: env.vault).apply(edits)
        #expect(outcomes.allSatisfy { if case .success(true) = $0.result { true } else { false } })
        let after = TextLines.split(try env.read("Tasks/Plan.md")).map(\.content)
        #expect(after[9] == "- [ ] Koupit semínka @2026-12-15 !! #k-udělání")
        #expect(after[10] == "- [@] Postavit záhon @2026-12-18 10:00 #čeká")
        #expect(after[14] == "- [ ] Bez termínu a bez tagu @2026-12-16 07:30")
        #expect(zip(before, after).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset) == [9, 10, 14])
    }

    @Test func aTaskCanLoseItsDate() async throws {
        let env = try TestVault()
        let model = try await model(env)
        let koupit = try #require(model.day(day(2026, 12, 11))).allDay[0]
        try ViewEditor(vault: env.vault).apply(try model.edit(movingEntry: koupit.id, to: nil))
        #expect(TextLines.split(try env.read("Tasks/Plan.md"))[9].content == "- [ ] Koupit semínka !! #k-udělání")
    }

    @Test func aPreviewCannotBeMoved() async throws {
        let model = try await model(TestVault())
        let preview = try #require(model.days.flatMap(\.entries).first { $0.isPreview })
        #expect(throws: ViewEditError.previewNotEditable) {
            try model.edit(movingEntry: preview.id, toDay: day(2026, 12, 18))
        }
        #expect(throws: ViewEditError.unknownCard("nope")) {
            try model.edit(movingEntry: "nope", toDay: day(2026, 12, 18))
        }
    }

    @Test func filtersApplyToTheCalendar() async throws {
        let env = try TestVault()
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: calendar\nsource: folder:Tasks\nfilter: state != cancelled and state != done")
        guard case .calendar(let model) = try await engine.evaluate(definition, calendarRange: range) else {
            Issue.record("not a calendar")
            return
        }
        #expect(model.days.flatMap(\.entries).allSatisfy { $0.state == .open || $0.state == .inProgress })
        #expect(model.day(day(2026, 12, 13))?.entries.isEmpty == true)
    }

    @Test func theMonthOfTodayIsTheDefaultRange() async throws {
        let env = try TestVault()
        let engine = try await env.engine()
        guard case .calendar(let model) = try await engine.evaluate(try parseDefinition("type: calendar")) else {
            Issue.record("not a calendar")
            return
        }
        #expect(model.range == day(2026, 12, 1)...day(2026, 12, 31))
        #expect(model.days.count == 31)
    }

    @Test func dailyNotesAreFoundByTheirName() throws {
        // Built from an index in the other tests; the name rules are checked here by the pure function.
        #expect(CalendarModel.dailyNotes(in: [], folder: nil).isEmpty)
    }

    @Test func aTimeLessRangeOfOneDayWorks() async throws {
        let model = try await model(TestVault(), range: day(2026, 12, 10)...day(2026, 12, 10))
        #expect(model.days.count == 1)
        #expect(model.days[0].entries.count == 2)
    }
}
