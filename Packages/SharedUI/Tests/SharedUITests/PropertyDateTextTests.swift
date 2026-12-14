import Foundation
import TasksKit
import Testing

@testable import SharedUI

@Suite struct PropertyDateTextTests {
    private let cs = Locale(identifier: "cs_CZ")
    private let us = Locale(identifier: "en_US")
    private func plain(_ text: String) -> String { String(text.map { $0.isWhitespace ? " " : $0 }) }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> TaskDate { TaskDate(year: y, month: m, day: d)! }

    @Test func czechHasNoPaddingForSingleDigitDayAndMonth() {
        #expect(plain(PropertyDateText.text(for: day(2027, 1, 1), locale: cs)) == "1. 1. 2027")
        #expect(plain(PropertyDateText.text(for: day(2026, 12, 10), locale: cs)) == "10. 12. 2026")
    }

    @Test func englishHasNoPaddingForSingleDigitDayAndMonth() {
        #expect(PropertyDateText.text(for: day(2027, 1, 1), locale: us) == "1/1/2027")
        #expect(PropertyDateText.text(for: day(2026, 12, 10), locale: us) == "12/10/2026")
    }

    @Test func aTypedDateIsParsedInTheLocaleOrder() {
        #expect(PropertyDateText.date(from: "1. 1. 2027", locale: cs) == day(2027, 1, 1))
        #expect(PropertyDateText.date(from: "5.3.2027", locale: cs) == day(2027, 3, 5))
        #expect(PropertyDateText.date(from: " 5. 3. 2027 ", locale: cs) == day(2027, 3, 5))
        #expect(PropertyDateText.date(from: "3/5/2027", locale: us) == day(2027, 3, 5))
        #expect(PropertyDateText.date(from: "03/05/2027", locale: us) == day(2027, 3, 5))
    }

    @Test func theIsoFormIsAcceptedInEveryLocale() {
        #expect(PropertyDateText.date(from: "2027-03-05", locale: cs) == day(2027, 3, 5))
        #expect(PropertyDateText.date(from: "2027-03-05", locale: us) == day(2027, 3, 5))
    }

    @Test func invalidInputIsRejected() {
        for text in ["", "abc", "31. 2. 2027", "32. 1. 2027", "1. 13. 2027", "1. 1.", "1. 1. 27", "13/1/2027"] {
            let locale = text.contains("/") ? us : cs
            #expect(PropertyDateText.date(from: text, locale: locale) == nil, "\(text)")
        }
    }

    @Test func textRoundTrips() {
        for locale in [cs, us] {
            let value = day(2027, 2, 9)
            let text = PropertyDateText.text(for: value, locale: locale)
            #expect(PropertyDateText.date(from: text, locale: locale) == value)
        }
    }

    /// A locale that writes other digits (`٥‏/٣‏/٢٠٢٧`) reads back what its field shows.
    @Test(arguments: ["ar_EG", "fa_IR"])
    func theDigitsOfTheLocaleAreReadBack(_ identifier: String) {
        let locale = Locale(identifier: identifier)
        let value = day(2027, 3, 5)
        let text = PropertyDateText.text(for: value, locale: locale)
        #expect(PropertyDateText.date(from: text, locale: locale) == value, "\(text)")
    }

    @Test func digitsThatAreNotDecimalAreRejected() {
        #expect(PropertyDateText.date(from: "1. 1. 202²", locale: cs) == nil)
    }
}
