import Foundation
import Testing

@testable import TasksKit

private let czech = Locale(identifier: "cs_CZ")
private let american = Locale(identifier: "en_US")

@Suite("Counts by the locale")
struct CountTextTests {
    @Test("a thousand and more has the separator of the locale")
    func separator() {
        #expect(CountText.number(1234, locale: american) == "1,234")
        #expect(CountText.number(1_234_567, locale: american) == "1,234,567")
        #expect(CountText.number(1234, locale: czech) == "1\u{00A0}234")
        #expect(CountText.number(999, locale: czech) == "999")
        #expect(CountText.number(0, locale: american) == "0")
    }

    @Test("a ratio writes both numbers by the locale")
    func ratio() {
        #expect(CountText.ratio(3, of: 12, locale: american) == "3/12")
        #expect(CountText.ratio(1500, of: 2000, locale: american) == "1,500/2,000")
        #expect(CountText.ratio(1500, of: 2000, locale: czech) == "1\u{00A0}500/2\u{00A0}000")
    }

    @Test("a count with a limit")
    func limited() {
        #expect(CountText.limited(2, limit: nil, locale: american) == "2")
        #expect(CountText.limited(1500, limit: 2000, locale: american) == "1,500 / 2,000")
        #expect(CountText.limited(1500, limit: 2000, locale: czech) == "1\u{00A0}500 / 2\u{00A0}000")
    }
}
