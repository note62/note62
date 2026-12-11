import Foundation
import MarkdownKit
import Testing

@testable import ViewsKit

@Suite struct ValueTests {
    @Test func parsesDatesWithAndWithoutTime() {
        #expect(ViewDate.parse("2026-12-10")?.description == "2026-12-10")
        #expect(ViewDate.parse("2026-12-10T09:30:00Z")?.secondOfDay == 9 * 3600 + 30 * 60)
        #expect(ViewDate.parse("2026-12-10 09:30")?.description == "2026-12-10T09:30:00")
        #expect(ViewDate.parse("2026-12-10T09:30:15.250+01:00")?.secondOfDay == 9 * 3600 + 30 * 60 + 15)
        #expect(ViewDate.parse("2026-02-30") == nil)
        #expect(ViewDate.parse("2026-12-10T25:00") == nil)
        #expect(ViewDate.parse("2026-12-10x") == nil)
        #expect(ViewDate.parse("10. 12. 2026") == nil)
        #expect(ViewDate.parse("") == nil)
        #expect(ViewDate(day: day(2026, 12, 10)) < ViewDate(day: day(2026, 12, 10), secondOfDay: 0))
        #expect(ViewDate(day: day(2026, 12, 10), secondOfDay: 100) < ViewDate(day: day(2026, 12, 11)))
    }

    @Test func infersTypesFromTexts() {
        #expect(ViewValue.infer("2026-12-10") == .date(ViewDate(day: day(2026, 12, 10))))
        #expect(ViewValue.infer("[[Plán zahrady]]") == .link("Plán zahrady"))
        #expect(ViewValue.infer("[[Plán#Fáze|text]]") == .link("Plán"))
        #expect(ViewValue.infer("[[a]] a [[b]]") == .text("[[a]] a [[b]]"))
        #expect(ViewValue.infer("   ") == .empty)
        #expect(ViewValue.infer("") == .empty)
        #expect(ViewValue.infer("Žluťoučký kůň") == .text("Žluťoučký kůň"))
    }

    @Test func readsFrontmatterValues() throws {
        let note = """
            ---
            text: Ahoj
            number: 3
            decimal: 1.5
            flag: true
            date: 2026-12-10
            empty:
            list: [a, 2, 2026-01-02]
            nested:
              k: v
            ---
            """
        let frontmatter = try #require(MarkdownDocument(note).frontmatter)
        func value(_ key: String) -> ViewValue? { frontmatter[key].map(ViewValue.init) }
        #expect(value("text") == .text("Ahoj"))
        #expect(value("number") == .number(3))
        #expect(value("decimal") == .number(1.5))
        #expect(value("flag") == .bool(true))
        #expect(value("date") == .date(ViewDate(day: day(2026, 12, 10))))
        #expect(value("empty") == .empty)
        #expect(value("list") == .list([.text("a"), .number(2), .date(ViewDate(day: day(2026, 1, 2)))]))
        #expect(value("nested") == .empty)
    }

    @Test func jsonKeepsBooleansAndNumbersApart() {
        let json = #"{"a":true,"b":1,"c":1.5,"d":"2026-12-10","e":null,"f":["x",2],"g":{"h":1},"i":false}"#
        let properties = FrontmatterJSON.properties(of: json)
        #expect(properties["a"] == .bool(true))
        #expect(properties["b"] == .number(1))
        #expect(properties["c"] == .number(1.5))
        #expect(properties["d"] == .date(ViewDate(day: day(2026, 12, 10))))
        #expect(properties["e"] == .empty)
        #expect(properties["f"] == .list([.text("x"), .number(2)]))
        #expect(properties["g"] == .empty)
        #expect(properties["i"] == .bool(false))
        #expect(FrontmatterJSON.properties(of: nil).isEmpty)
        #expect(FrontmatterJSON.properties(of: "{damaged").isEmpty)
    }

    @Test func parsesCellInput() {
        #expect(ViewValue.parse("1,5", as: .number) == .number(1.5))
        #expect(ViewValue.parse(" 42 ", as: .number) == .number(42))
        #expect(ViewValue.parse("abc", as: .number) == nil)
        #expect(ViewValue.parse("1e3", as: .number) == nil)
        #expect(ViewValue.parse("nan", as: .number) == nil)
        #expect(ViewValue.parse("", as: .number) == .empty)
        #expect(ViewValue.parse("ano", as: .bool) == .bool(true))
        #expect(ViewValue.parse("0", as: .bool) == .bool(false))
        #expect(ViewValue.parse("možná", as: .bool) == nil)
        #expect(ViewValue.parse("2026-12-11", as: .date) == .date(ViewDate(day: day(2026, 12, 11))))
        #expect(ViewValue.parse("zítra", as: .date) == nil)
        #expect(ViewValue.parse("a, b ,, č", as: .list) == .list([.text("a"), .text("b"), .text("č")]))
        #expect(ViewValue.parse("Plán", as: .link) == .link("Plán"))
        #expect(ViewValue.parse("[[Plán]]", as: .link) == .link("Plán"))
    }

    @Test func emptyValues() {
        #expect(ViewValue.empty.isEmpty)
        #expect(ViewValue.text("  ").isEmpty)
        #expect(ViewValue.list([]).isEmpty)
        #expect(ViewValue.list([.text(""), .empty]).isEmpty)
        #expect(!ViewValue.number(0).isEmpty)
        #expect(!ViewValue.bool(false).isEmpty)
    }

    @Test func displayText() {
        #expect(ViewValue.number(3).displayText == "3")
        #expect(ViewValue.number(450.5).displayText == "450.5")
        #expect(ViewValue.list([.text("a"), .empty, .number(2)]).displayText == "a, 2")
        #expect(ViewValue.date(ViewDate(day: day(2026, 12, 10))).displayText == "2026-12-10")
    }

    @Test func textOrderIgnoresCaseAndDiacriticsAndReadsNumbers() {
        #expect(ViewValue.compareText("abc", "ABD") < 0)
        #expect(ViewValue.compareText("Zahrada 2", "zahrada 10") < 0)
        #expect(ViewValue.compareText("čaj", "Čaj") != 0)  // never equal for different scalars
        #expect(ViewValue.compareText("e\u{301}", "é") == 0)  // NFC and NFD are one text
        #expect(ViewValue.compareText("a", "a") == 0)
    }

    @Test func sortingIsStableAndKeepsEmptyValuesLast() {
        struct Item { var key: ViewValue; var name: String }
        let items = [
            Item(key: .number(2), name: "a"), Item(key: .empty, name: "b"), Item(key: .number(1), name: "c"),
            Item(key: .number(2), name: "d"), Item(key: .empty, name: "e"),
        ]
        let ascending = ViewOrdering.sorted(items, by: [ViewSort(column: "k")]) { item, _ in item.key }
        #expect(ascending.map(\.name) == ["c", "a", "d", "b", "e"])
        let descending = ViewOrdering.sorted(items, by: [ViewSort(column: "k", direction: .descending)]) { item, _ in
            item.key
        }
        #expect(descending.map(\.name) == ["a", "d", "c", "b", "e"])
    }

    @Test func mixedTypesDoNotCrashAndOrderByType() {
        let values: [ViewValue] = [
            .text("x"), .number(1), .bool(true), .list([.text("a")]), .date(ViewDate(day: day(2026, 1, 1))),
        ]
        let sorted = ViewOrdering.sorted(values, by: [ViewSort(column: "k")]) { item, _ in item }
        #expect(sorted.first == .number(1))
        #expect(sorted.count == 5)
    }

    @Test func listsWithEmptyElementsHaveATotalOrder() {
        let a = ViewValue.list([.number(0), .number(2)])
        let b = ViewValue.list([.number(1), .number(0)])
        let gap = ViewValue.list([.empty, .number(1)])
        #expect(ViewValue.order(a, b) < 0 && ViewValue.order(b, gap) < 0 && ViewValue.order(a, gap) < 0)
        #expect(ViewValue.order(gap, a) > 0 && ViewValue.order(gap, b) > 0)
        #expect(ViewValue.order(gap, gap) == 0)
    }
}
