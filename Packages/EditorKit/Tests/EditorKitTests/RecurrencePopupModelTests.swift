#if canImport(AppKit)
import Foundation
import TasksKit
import Testing

@testable import EditorKit

@MainActor
@Suite struct RecurrencePopupModelTests {
    private let today = TaskDate(year: 2026, month: 12, day: 21)!

    private func model(_ token: String?) -> DatePopupModel {
        let recurrence = token.flatMap { TaskItem.parse(line: "- [ ] a " + $0)?.recurrence }
        return DatePopupModel(
            value: DatePickerValue(date: today, recurrence: recurrence), allowsRecurrence: true, today: today,
            locale: Locale(identifier: "en_US"))
    }

    @Test func aRecurrenceThatIsNoQuickChoiceOpensTheCustomEditorFilledIn() {
        let custom = model("every 2 weeks on mon,thu 5x")
        #expect(custom.recurrenceChoice == .custom)
        #expect(custom.draft?.weekdays == [.mon, .thu])
        #expect(custom.intervalText == "2")
        #expect(custom.countText == "5")
        #expect(custom.value.recurrence?.token == "every 2 weeks on mon,thu 5x")

        let weekly = model("every week")
        #expect(weekly.recurrenceChoice == .weekly)
        #expect(weekly.draft == nil)
        #expect(model(nil).recurrenceChoice == .none)
    }

    @Test func quickChoicesSetTheValueAndCustomKeepsIt() {
        let popup = model("every month")
        var layoutChanges = 0
        popup.onLayoutChange = { layoutChanges += 1 }
        popup.chooseRecurrence(.custom)
        #expect(popup.draft?.unit == .month)
        #expect(popup.value.recurrence?.token == "every month")
        popup.setIntervalText("3")
        #expect(popup.value.recurrence?.token == "every 3 months")
        popup.chooseRecurrence(.weekdays)
        #expect(popup.draft == nil)
        #expect(popup.value.recurrence?.token == "every weekday")
        popup.chooseRecurrence(.none)
        #expect(popup.value.recurrence == nil)
        #expect(layoutChanges == 4)
    }

    @Test func aChangeOfTheSummaryOrPreviewRemeasuresThePanel() {
        let popup = model("every day 1x")
        var layoutChanges = 0
        popup.onLayoutChange = { layoutChanges += 1 }
        // `1x` has no next date, `2x` adds the row of the next dates.
        popup.setCountText("2")
        #expect(layoutChanges == 1)
        popup.move(days: 1)
        #expect(layoutChanges == 2)
        // Without the custom editor there is no summary: nothing to measure.
        popup.chooseRecurrence(.daily)
        layoutChanges = 0
        popup.move(days: 1)
        #expect(layoutChanges == 0)
    }

    @Test func anInvalidNumberOrDayBlocksTheInsertion() {
        let popup = model("every 2 days")
        var accepted: [DatePickerValue] = []
        popup.onAccept = { accepted.append($0) }
        popup.setIntervalText("0")
        #expect(!popup.isRecurrenceValid)
        popup.accept()
        #expect(accepted.isEmpty)
        popup.setIntervalText("4")
        popup.editDraft { $0.endKind = .onDate }
        popup.setEndDateText("13/45/2027")
        #expect(!popup.isRecurrenceValid)
        popup.setEndDateText("6/30/2027")
        #expect(popup.isRecurrenceValid)
        popup.accept()
        #expect(accepted.map { $0.recurrence?.token } == ["every 4 days until 2027-06-30"])
    }
}
#endif
