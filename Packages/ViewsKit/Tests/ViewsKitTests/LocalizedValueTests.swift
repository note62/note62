import Foundation
import Testing

@testable import ViewsKit

private let czech = Locale(identifier: "cs_CZ")
private let american = Locale(identifier: "en_US")
private let british = Locale(identifier: "en_GB")

private func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
}

@Suite struct LocalizedValueTests {
    private let day = ViewDate.parse("2026-12-10")!
    private let moment = ViewDate.parse("2026-12-10T15:05:00")!

    @Test func aDateIsShownInTheFormOfTheLocale() {
        #expect(plain(day.formatted(locale: american)) == "12/10/2026")
        #expect(plain(day.formatted(locale: british)) == "10/12/2026")
        #expect(plain(day.formatted(locale: czech)) == "10. 12. 2026")
    }

    @Test func aTimeFollowsTheClockOfTheLocale() {
        #expect(plain(moment.formatted(locale: american)).hasSuffix("3:05 PM"))
        #expect(plain(moment.formatted(locale: british)).hasSuffix("15:05"))
        #expect(plain(moment.formatted(locale: czech)).hasSuffix("15:05"))
        let withSeconds = ViewDate.parse("2026-12-10T15:05:09")!
        #expect(plain(withSeconds.formatted(locale: british)).hasSuffix("15:05:09"))
    }

    @Test func aNumberHasTheSeparatorsOfTheLocale() {
        #expect(ViewValue.number(1234.5).localizedText(locale: american) == "1,234.5")
        #expect(plain(ViewValue.number(1234.5).localizedText(locale: czech)) == "1 234,5")
        #expect(ViewValue.number(5).localizedText(locale: czech) == "5")
        #expect(ViewValue.number(0.1).localizedText(locale: czech) == "0,1")
        #expect(ViewValue.number(1234.5).editText(locale: czech) == "1234,5")
        #expect(ViewValue.number(1234.5).editText(locale: american) == "1234.5")
    }

    @Test func otherValuesAreShownAsTheyWere() {
        #expect(ViewValue.text("a").localizedText(locale: czech) == "a")
        #expect(ViewValue.bool(true).localizedText(locale: czech) == "true")
        #expect(ViewValue.link("Kolo").localizedText(locale: czech) == "Kolo")
        let list = ViewValue.list([.number(1.5), .date(day), .text("x")])
        #expect(plain(list.localizedText(locale: czech)) == "1,5, 10. 12. 2026, x")
    }

    @Test func aTypedNumberIsReadInEitherForm() {
        #expect(ViewValue.parse("1 234,5", as: .number, locale: czech) == .number(1234.5))
        #expect(ViewValue.parse("1234,5", as: .number, locale: czech) == .number(1234.5))
        #expect(ViewValue.parse("1234.5", as: .number, locale: czech) == .number(1234.5))
        #expect(ViewValue.parse("1,234.5", as: .number, locale: american) == .number(1234.5))
        #expect(ViewValue.parse("1,5", as: .number, locale: american) == .number(1.5))
        #expect(ViewValue.parse("-2,5", as: .number, locale: czech) == .number(-2.5))
        #expect(ViewValue.parse("1.234,5", as: .number, locale: Locale(identifier: "de_DE")) == .number(1234.5))
        #expect(ViewValue.parse("abc", as: .number, locale: czech) == nil)
        #expect(ViewValue.parse("1e3", as: .number, locale: czech) == nil)
        #expect(ViewValue.parse("  ", as: .number, locale: czech) == .empty)
    }

    @Test func aTypedDateIsReadInEitherForm() {
        #expect(ViewValue.parse("10. 12. 2026", as: .date, locale: czech) == .date(day))
        #expect(ViewValue.parse("12/10/2026", as: .date, locale: american) == .date(day))
        #expect(ViewValue.parse("10/12/2026", as: .date, locale: british) == .date(day))
        #expect(ViewValue.parse("2026-12-10", as: .date, locale: american) == .date(day))
        #expect(ViewValue.parse("10. 12. 2026 15:05", as: .date, locale: czech) == .date(moment))
        #expect(ViewValue.parse("12/10/2026, 3:05 PM", as: .date, locale: american) == .date(moment))
        let withSeconds = ViewDate.parse("2026-12-10T15:05:09")!
        #expect(ViewValue.parse("10/12/2026, 15:05:09", as: .date, locale: british) == .date(withSeconds))
        #expect(ViewValue.parse("31. 2. 2026", as: .date, locale: czech) == nil)
        #expect(ViewValue.parse("tomorrow", as: .date, locale: american) == nil)
    }

    /// A list is edited in the stored form, so a decimal comma does not split an item in two.
    @Test func aListIsEditedInTheFormItsParserReads() throws {
        let list = ViewValue.list([.number(1.5), .text("x"), .date(day)])
        let text = list.editText(locale: czech)
        #expect(text == "1.5, x, 2026-12-10")
        let edited = try #require(ViewValue.parse(text.replacingOccurrences(of: "x", with: "y"), as: .list, locale: czech))
        #expect(edited == ViewValue.parse("1.5, y, 2026-12-10", as: .list))
    }

    /// A number the fixed number of places would round keeps its digits.
    @Test func aSmallNumberIsNotRoundedAway() {
        #expect(ViewValue.number(0.000_000_000_000_000_1).localizedText(locale: american) == "0.0000000000000001")
        #expect(ViewValue.number(0.000_000_000_000_001_4).editText(locale: czech) == "0,0000000000000014")
        #expect(ViewValue.number(1234.5).localizedText(locale: american) == "1,234.5")
    }

    @Test func whatIsShownForEditingIsReadBack() {
        for locale in [czech, american, british] {
            for value in [ViewValue.number(1234.5), .number(-7), .date(day), .date(moment)] {
                let type: ViewValueType = value.type ?? .text
                #expect(ViewValue.parse(value.editText(locale: locale), as: type, locale: locale) == value)
            }
        }
    }

    @Test func theStoredFormDoesNotDependOnTheLocale() {
        #expect(ViewValue.date(day).displayText == "2026-12-10")
        #expect(ViewValue.date(moment).displayText == "2026-12-10T15:05:00")
        #expect(ViewValue.number(1234.5).displayText == "1234.5")
        let typed = ViewValue.parse("10. 12. 2026 15:05", as: .date, locale: czech)
        #expect(typed?.displayText == "2026-12-10T15:05:00")
    }
}
