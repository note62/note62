import Foundation
import Testing

@testable import TasksKit

private let czech = Locale(identifier: "cs_CZ")
private let american = Locale(identifier: "en_US")
private let british = Locale(identifier: "en_GB")

/// The narrow no-break space that newer ICU puts before `AM` is the same text for these tests as a plain space.
private func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
}

@Suite struct TaskLocalizedTests {
    private let day = TaskDate(year: 2026, month: 12, day: 10)!

    @Test func aDayIsWrittenInTheOrderOfTheLocale() {
        #expect(plain(day.numericText(locale: american)) == "12/10/2026")
        #expect(plain(day.numericText(locale: british)) == "10/12/2026")
        #expect(plain(day.numericText(locale: czech)) == "10. 12. 2026")
    }

    @Test func aFullDayHasTheNamesOfTheWeekdayAndTheMonth() {
        #expect(day.fullText(locale: american).contains("Thursday"))
        #expect(day.fullText(locale: american).contains("December"))
        #expect(day.fullText(locale: czech).contains("čtvrtek"))
        #expect(day.fullText(locale: czech).contains("prosince"))
    }

    @Test func aTimeFollowsTheClockOfTheLocale() throws {
        let time = try #require(TaskTime(hour: 15, minute: 5))
        #expect(plain(time.formatted(locale: american)) == "3:05 PM")
        #expect(plain(time.formatted(locale: british)) == "15:05")
        #expect(plain(time.formatted(locale: czech)) == "15:05")
        let morning = try #require(TaskTime(hour: 9, minute: 30))
        #expect(plain(morning.formatted(locale: american)) == "9:30 AM")
        #expect(plain(morning.formatted(locale: czech)) == "9:30")
    }

    /// What the formatter writes is read back also in a locale with other digits (`٣:٠٥ م`).
    @Test func aTimeAndADayWrittenWithOtherDigitsAreReadBack() throws {
        let time = try #require(TaskTime(hour: 15, minute: 5))
        for identifier in ["ar_EG", "fa_IR", "cs_CZ", "en_US"] {
            let locale = Locale(identifier: identifier)
            #expect(TaskTime.parse(localized: time.formatted(locale: locale), locale: locale) == time, "\(identifier)")
        }
        let egypt = Locale(identifier: "ar_EG")
        #expect(TaskDate.parse(localized: day.numericText(locale: egypt), locale: egypt) == day)
    }

    @Test func aTypedTimeIsReadInEitherClock() {
        #expect(TaskTime.parse(localized: "9:30", locale: czech) == TaskTime(hour: 9, minute: 30))
        #expect(TaskTime.parse(localized: "9.30", locale: czech) == TaskTime(hour: 9, minute: 30))
        #expect(TaskTime.parse(localized: "0930", locale: british) == TaskTime(hour: 9, minute: 30))
        #expect(TaskTime.parse(localized: "3:05 PM", locale: american) == TaskTime(hour: 15, minute: 5))
        #expect(TaskTime.parse(localized: "3:05\u{202F}pm", locale: american) == TaskTime(hour: 15, minute: 5))
        #expect(TaskTime.parse(localized: "12:15 AM", locale: american) == TaskTime(hour: 0, minute: 15))
        #expect(TaskTime.parse(localized: "12 PM", locale: american) == TaskTime(hour: 12, minute: 0))
        #expect(TaskTime.parse(localized: "13:00 PM", locale: american) == nil)
        #expect(TaskTime.parse(localized: "25:00", locale: czech) == nil)
        #expect(TaskTime.parse(localized: "abc", locale: czech) == nil)
        #expect(TaskTime.parse(localized: "9:3", locale: czech) == nil)
    }

    @Test func whatIsShownCanBeTypedBack() throws {
        for locale in [czech, american, british] {
            for hour in [0, 7, 12, 15, 23] {
                let time = try #require(TaskTime(hour: hour, minute: 45))
                #expect(TaskTime.parse(localized: time.formatted(locale: locale), locale: locale) == time)
            }
        }
    }

    @Test func aTypedDayIsReadInTheOrderOfTheLocale() {
        #expect(TaskDate.parse(localized: "12/10/2026", locale: american) == day)
        #expect(TaskDate.parse(localized: "10/12/2026", locale: british) == day)
        #expect(TaskDate.parse(localized: "10. 12. 2026", locale: czech) == day)
        #expect(TaskDate.parse(localized: "10.12.2026", locale: czech) == day)
        #expect(TaskDate.parse(localized: "2026-12-10", locale: american) == day)
        #expect(TaskDate.parse(localized: "31. 2. 2026", locale: czech) == nil)
        #expect(TaskDate.parse(localized: "10. 12. 26", locale: czech) == nil)
        #expect(TaskDate.parse(localized: "10. 12.", locale: czech) == nil)
    }

    @Test func theStoredFormIsNotChanged() throws {
        #expect(day.description == "2026-12-10")
        #expect(try #require(TaskTime(hour: 9, minute: 5)).description == "09:05")
    }

    @Test func whatTheFormatterWritesIsReadBackInManyLocales() throws {
        let identifiers = [
            "es_CO", "es_AR", "zh_Hans_SG", "zh_Hans_CN", "vi_VN", "en_IN", "hi_IN", "ja_JP", "ko_KR", "ar_EG",
            "fa_IR", "fi_FI", "de_DE", "fr_FR", "cs_CZ", "en_US", "en_GB",
        ]
        for identifier in identifiers {
            let locale = Locale(identifier: identifier)
            for hour in [0, 9, 12, 15, 23] {
                let time = try #require(TaskTime(hour: hour, minute: 5))
                #expect(
                    TaskTime.parse(localized: time.formatted(locale: locale), locale: locale) == time, "\(identifier)")
            }
            #expect(TaskDate.parse(localized: day.numericText(locale: locale), locale: locale) == day, "\(identifier)")
        }
    }

    @Test func aMarkerWithNonBreakingSpacesIsRead() {
        let colombian = Locale(identifier: "es_CO")
        #expect(
            TaskTime.parse(localized: "3:05\u{00A0}p.\u{00A0}m.", locale: colombian) == TaskTime(hour: 15, minute: 5))
        #expect(TaskTime.parse(localized: "3:05 p. m.", locale: colombian) == TaskTime(hour: 15, minute: 5))
        // An unknown marker is refused rather than dropped.
        #expect(TaskTime.parse(localized: "下午3:05", locale: american) == nil)
    }
}
