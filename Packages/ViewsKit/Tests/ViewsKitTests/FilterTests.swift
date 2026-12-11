import Foundation
import Testing

@testable import ViewsKit

@Suite struct FilterTests {
    private func filter(_ condition: FilterCondition) -> ViewFilter { ViewFilter(field: "f", condition: condition) }

    private func matches(_ condition: FilterCondition, _ value: ViewValue) -> Bool {
        filter(condition).matches(value, context: testContext)
    }

    @Test func textComparisonIgnoresCaseAndNormalization() {
        #expect(matches(.equals("ACTIVE"), .text("active")))
        #expect(matches(.equals("dům"), .text("DU\u{030A}M")))
        #expect(matches(.equals("café"), .text("cafe\u{301}")))
        #expect(!matches(.equals("done"), .text("active")))
        #expect(matches(.notEquals("done"), .text("active")))
        #expect(!matches(.notEquals("DONE"), .text("done")))
    }

    @Test func emptyValues() {
        #expect(!matches(.equals("done"), .empty))
        #expect(matches(.notEquals("done"), .empty))  // `status != done` holds for notes without a status
        #expect(matches(.equals(""), .empty))
        #expect(!matches(.less("5"), .empty))
        #expect(!matches(.greater("5"), .empty))
        #expect(!matches(.contains("a"), .empty))
        #expect(matches(.isEmpty, .empty))
        #expect(matches(.isEmpty, .text("  ")))
        #expect(matches(.isEmpty, .list([])))
        #expect(!matches(.isNotEmpty, .empty))
        #expect(matches(.isNotEmpty, .number(0)))
        #expect(matches(.isNotEmpty, .bool(false)))
    }

    @Test func numbers() {
        #expect(matches(.equals("1200"), .number(1200)))
        #expect(matches(.equals("450,5"), .number(450.5)))
        #expect(matches(.greater("1000"), .number(1200)))
        #expect(matches(.greaterOrEqual("1200"), .number(1200)))
        #expect(!matches(.less("1200"), .number(1200)))
        #expect(matches(.lessOrEqual("1200"), .number(1200)))
        #expect(!matches(.greater("abc"), .number(5)))  // not a number: no match
        #expect(matches(.notEquals("abc"), .number(5)))
    }

    @Test func dates() {
        let value = ViewValue.date(ViewDate(day: day(2026, 12, 10)))
        #expect(matches(.equals("2026-12-10"), value))
        #expect(matches(.equals("today"), value))
        #expect(matches(.equals("dnes"), value))
        #expect(matches(.less("2026-12-11"), value))
        #expect(matches(.greaterOrEqual("2026-12-10"), value))
        #expect(!matches(.greater("2026-12-10"), value))
        #expect(!matches(.equals("zítra"), value))
        // A date without a time matches every time of the day; a date with a time is exact.
        let timed = ViewValue.date(ViewDate(day: day(2026, 12, 10), secondOfDay: 9 * 3600))
        #expect(matches(.equals("2026-12-10"), timed))
        #expect(matches(.equals("2026-12-10T09:00"), timed))
        #expect(!matches(.equals("2026-12-10T10:00"), timed))
        #expect(matches(.less("2026-12-10T10:00"), timed))
    }

    @Test func relativeDates() {
        func date(_ month: Int, _ dayOfMonth: Int) -> ViewValue { .date(ViewDate(day: day(2026, month, dayOfMonth))) }
        #expect(matches(.withinLastDays(7), date(12, 10)))  // today counts
        #expect(matches(.withinLastDays(7), date(12, 4)))  // 7 days: 4 to 10 December
        #expect(!matches(.withinLastDays(7), date(12, 3)))
        #expect(!matches(.withinLastDays(7), date(12, 11)))  // the future is not "last"
        #expect(matches(.withinLastDays(1), date(12, 10)))
        #expect(!matches(.withinLastDays(1), date(12, 9)))
        #expect(!matches(.withinLastDays(7), .text("2026-12-10")))
        #expect(!matches(.withinLastDays(7), .empty))
    }

    @Test func booleans() {
        #expect(matches(.equals("true"), .bool(true)))
        #expect(matches(.equals("ano"), .bool(true)))
        #expect(matches(.equals("ne"), .bool(false)))
        #expect(!matches(.equals("ne"), .bool(true)))
        #expect(!matches(.equals("maybe"), .bool(true)))
    }

    @Test func lists() {
        let tags = ViewValue.list([.text("kolo"), .text("Sport")])
        #expect(matches(.equals("sport"), tags))
        #expect(matches(.contains("olo"), tags))
        #expect(!matches(.equals("zahrada"), tags))
        #expect(matches(.notEquals("zahrada"), tags))
        #expect(!matches(.notEquals("kolo"), tags))  // `!=` holds when no element equals
        #expect(matches(.greater("a"), tags))  // one element is enough
        #expect(matches(.isNotEmpty, tags))
    }

    @Test func contains() {
        #expect(matches(.contains("ROZ"), .text("Zahrada rozpočet")))
        #expect(matches(.contains("20"), .number(1200)))
        #expect(matches(.contains("2026-12"), .date(ViewDate(day: day(2026, 12, 10)))))
        #expect(!matches(.contains("x"), .text("abc")))
    }

    @Test func linksCompareByTarget() {
        #expect(matches(.equals("[[Plán]]"), .link("plán")))
        #expect(matches(.equals("Plán"), .link("Plán")))
        #expect(!matches(.less("a"), .link("Plán")))
    }

    @Test func allConditionsHaveToHold() throws {
        let definition = try parseDefinition("type: table\nfilter: a = 1 and b contains x")
        func note(_ a: ViewValue, _ b: ViewValue) -> Bool {
            definition.filters.allMatch(context: testContext) { $0 == "a" ? a : b }
        }
        #expect(note(.number(1), .text("xyz")))
        #expect(!note(.number(2), .text("xyz")))
        #expect(!note(.number(1), .text("abc")))
    }

    @Test func relationalTextFiltersAgreeWithEquality() {
        let stored = ViewValue.text("DONE")
        #expect(matches(.equals("done"), stored))
        #expect(!matches(.less("done"), stored) && !matches(.greater("done"), stored))
        #expect(matches(.lessOrEqual("done"), stored) && matches(.greaterOrEqual("done"), stored))
        #expect(matches(.less("zebra"), stored) && matches(.greater("alpha"), stored))
    }
}
