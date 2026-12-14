import Foundation
import TasksKit
import Testing

@testable import ViewsKit

// What the formatters write for a locale is read back as exactly the same value, for the locales that matter most and
// for every locale of the system. A text that cannot be read is tolerated for an exotic locale, a different value is not.

private let named = [
    "es_CO", "es_AR", "zh_Hans_SG", "zh_Hans_CN", "vi_VN", "en_IN", "hi_IN", "ja_JP", "ko_KR", "ar_EG", "fa_IR",
    "fi_FI", "de_DE", "fr_FR", "cs_CZ", "en_US", "en_GB",
]

private let numbers: [Double] = [0, 12, -12, 0.125, -0.5, 1234.5, -1234.5, 1_234_567.125, -12_345_678.25, 1e9 + 0.25]

private func dates() -> [ViewDate] {
    let day = TaskDate(year: 2026, month: 12, day: 10)!
    return [
        nil, 0, 5 * 60, 9 * 3600 + 5 * 60, 12 * 3600, 15 * 3600 + 5 * 60, 23 * 3600 + 59 * 60, 15 * 3600 + 5 * 60 + 30,
    ]
    .map { ViewDate(day: day, secondOfDay: $0) }
}

private struct Tally {
    var checked = 0
    var unread = 0
    var wrong: [String] = []
    var unreadList: [String] = []

    mutating func record<T: Equatable>(_ expected: T, _ read: T?, _ shown: String, _ locale: String) {
        checked += 1
        if read == nil {
            unread += 1
            unreadList.append("\(locale): \(shown)")
        } else if read != expected {
            wrong.append("\(locale): \(shown)")
        }
    }
}

private func roundTrip(_ identifiers: [String]) -> Tally {
    var tally = Tally()
    for identifier in identifiers {
        let locale = Locale(identifier: identifier)
        for date in dates() {
            let shown = date.formatted(locale: locale)
            tally.record(date, ViewDate.parse(localized: shown, locale: locale), shown, identifier)
        }
        for hour in [0, 1, 9, 12, 13, 15, 23] {
            let time = TaskTime(hour: hour, minute: 5)!
            let shown = time.formatted(locale: locale)
            tally.record(time, TaskTime.parse(localized: shown, locale: locale), shown, identifier)
        }
        let day = TaskDate(year: 2026, month: 12, day: 10)!
        let shownDay = day.numericText(locale: locale)
        tally.record(day, TaskDate.parse(localized: shownDay, locale: locale), shownDay, identifier)
        for number in numbers {
            for grouping in [true, false] {
                let value = ViewValue.number(number)
                let shown = grouping ? value.localizedText(locale: locale) : value.editText(locale: locale)
                let read = ViewValue.parse(shown, as: .number, locale: locale)
                tally.record(ViewValue.number(number), read, shown, identifier)
            }
        }
    }
    return tally
}

@Suite struct LocalizedRoundTripTests {
    @Test func whatIsShownIsReadBackInTheMainLocales() {
        let tally = roundTrip(named)
        #expect(tally.wrong.isEmpty, "\(tally.wrong)")
        #expect(tally.unread == 0, "\(tally.unreadList)")
    }

    @Test func whatIsShownIsReadBackInEveryLocaleOfTheSystem() {
        let identifiers = Locale.availableIdentifiers.sorted()
        let tally = roundTrip(identifiers)
        #expect(!identifiers.isEmpty)
        // Never another value than the one shown; a text that cannot be read is allowed only rarely.
        #expect(tally.wrong.isEmpty, "\(tally.wrong.prefix(20)) \(tally.unreadList.prefix(40))")
        #expect(tally.unread * 100 <= tally.checked, "\(tally.unread) of \(tally.checked) are not read")
        print("round trip: \(identifiers.count) locales, \(tally.checked) checks, \(tally.unread) not read")
    }

    @Test func aTimeOfTheAfternoonIsNeverReadAsTheMorning() {
        let chinese = Locale(identifier: "zh_Hans_SG")
        let moment = ViewDate(day: TaskDate(year: 2026, month: 12, day: 10)!, secondOfDay: 15 * 3600 + 5 * 60)
        #expect(
            ViewDate.parse(localized: "2026年12月10日 下午3:05", locale: chinese)
                != ViewDate(
                    day: moment.day, secondOfDay: 3 * 3600 + 5 * 60))
        #expect(ViewDate.parse(localized: "10/12/2026 下午 3:05", locale: Locale(identifier: "en_GB")) == nil)
    }

    @Test func aTimeBeforeTheDateAndNonBreakingMarkersAreRead() {
        let vietnamese = Locale(identifier: "vi_VN")
        let moment = ViewDate(day: TaskDate(year: 2026, month: 12, day: 10)!, secondOfDay: 15 * 3600 + 5 * 60)
        #expect(ViewDate.parse(localized: "15:05 10/12/2026", locale: vietnamese) == moment)
        #expect(
            TaskTime.parse(localized: "3:05\u{00A0}p.\u{00A0}m.", locale: Locale(identifier: "es_CO"))
                == TaskTime(hour: 15, minute: 5))
        #expect(
            ViewValue.parse("12,34,567.125", as: .number, locale: Locale(identifier: "en_IN")) == .number(1_234_567.125)
        )
    }
}
