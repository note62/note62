#if canImport(AppKit)
import Foundation
import TasksKit
import Testing

@testable import EditorKit

@MainActor
@Suite struct DatePopupLocaleTests {
    private let today = TaskDate(year: 2026, month: 12, day: 10)!

    private func model(time: TaskTime?, locale: String) -> DatePopupModel {
        DatePopupModel(
            value: DatePickerValue(date: today, time: time), today: today, locale: Locale(identifier: locale))
    }

    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    @Test func theTimeFieldFollowsTheClockOfTheLocale() {
        let time = TaskTime(hour: 15, minute: 5)
        #expect(plain(model(time: time, locale: "en_US").timeText) == "3:05 PM")
        #expect(model(time: time, locale: "en_GB").timeText == "15:05")
        #expect(model(time: time, locale: "cs_CZ").timeText == "15:05")
        #expect(plain(model(time: nil, locale: "en_US").timeExample) == "9:30 AM")
        #expect(model(time: nil, locale: "cs_CZ").timeExample == "9:30")
    }

    @Test func aTimeTypedInTheLocaleIsInsertedInTheWrittenForm() {
        let american = model(time: nil, locale: "en_US")
        american.timeText = "3:05 pm"
        #expect(american.isTimeValid)
        #expect(american.typedTime == TaskTime(hour: 15, minute: 5))
        american.timeText = "13:00 pm"
        #expect(!american.isTimeValid)
        let czech = model(time: nil, locale: "cs_CZ")
        czech.timeText = "9.30"
        #expect(czech.typedTime == TaskTime(hour: 9, minute: 30))
        var inserted: DatePickerValue?
        czech.onAccept = { inserted = $0 }
        czech.accept()
        #expect(inserted?.time?.description == "09:30")
    }

    @Test func removingTheTimeEmptiesTheField() {
        let american = model(time: TaskTime(hour: 7, minute: 0), locale: "en_US")
        american.choose(.noTime)
        #expect(american.timeText.isEmpty)
    }

    @Test func aModelWithoutTimeNeverReturnsOne() {
        let model = DatePopupModel(
            value: DatePickerValue(date: today, time: TaskTime(hour: 9, minute: 30)), allowsTime: false, today: today)
        #expect(model.timeText.isEmpty)
        #expect(model.isTimeValid)
        var accepted: DatePickerValue?
        model.onAccept = { accepted = $0 }
        model.timeText = "garbage"
        model.accept()
        #expect(accepted == DatePickerValue(date: today))
    }
}
#endif
