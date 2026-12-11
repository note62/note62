import Foundation
import IndexKit
import Testing

@testable import ViewsKit

@Suite struct TableTests {
    private func note(
        _ path: String, title: String? = nil, _ properties: [String: ViewValue] = [:], tags: [String] = [],
        open: Int = 0, total: Int = 0, backlinks: Int = 0, modified: TimeInterval = 1_700_000_000
    ) -> ViewNote {
        let name = title ?? String(path.dropLast(3))
        return ViewNote(
            path: path, title: name, modified: Date(timeIntervalSince1970: modified), size: 100, properties: properties,
            tags: tags, openTasks: open, totalTasks: total, backlinks: backlinks)
    }

    // MARK: Pure evaluation

    @Test func filtersSortsAndLimits() throws {
        let notes = [
            note("a.md", ["n": .number(3), "s": .text("x")]),
            note("b.md", ["n": .number(1), "s": .text("y")]),
            note("c.md", ["s": .text("x")]),
            note("d.md", ["n": .number(2), "s": .text("x")]),
        ]
        let definition = try parseDefinition("type: table\ncolumns: [title, n]\nfilter: s = x\nsort: n desc\nlimit: 2")
        let result = definition.evaluateTable(notes, context: testContext)
        #expect(result.rows.map(\.title) == ["a", "d"])
        #expect(result.rowCount == 2)
        #expect(result.groups.count == 1 && result.groupColumn == nil)
        #expect(result.columns.map(\.type) == [.text, .number])
    }

    @Test func sortIsStableAndEmptyValuesAreLastInBothDirections() throws {
        let notes = (0..<6).map { index in
            note("n\(index).md", index % 2 == 0 ? ["k": .number(1)] : [:])
        }
        for direction in ["", " desc"] {
            let definition = try parseDefinition("type: table\ncolumns: [title]\nsort: k\(direction)")
            let result = definition.evaluateTable(notes, context: testContext)
            #expect(result.rows.map(\.title) == ["n0", "n2", "n4", "n1", "n3", "n5"], "k\(direction)")
        }
    }

    @Test func groupsByAColumnAndTotalsEachGroup() throws {
        let notes = [
            note("a.md", ["area": .text("dům"), "price": .number(10)]),
            note("b.md", ["area": .text("Sport"), "price": .number(5)]),
            note("c.md", ["area": .text("DŮM"), "price": .number(20)]),
            note("d.md", ["price": .number(1)]),
            note("e.md", ["area": .text("sport")]),
        ]
        let definition = try parseDefinition(
            "type: table\ncolumns: [title, price]\ngroup: area\ntotals: price sum, price avg, title count")
        let result = definition.evaluateTable(notes, context: testContext)
        #expect(result.groupColumn == "area")
        #expect(result.groups.map { $0.rows.map(\.title) } == [["a", "c"], ["b", "e"], ["d"]])
        #expect(result.groups.map(\.key.displayText) == ["dům", "Sport", ""])  // case-insensitive groups, empty last
        #expect(result.groups[0].totals.map(\.value) == [.number(30), .number(15), .number(2)])
        #expect(result.groups[1].totals.map(\.value) == [.number(5), .number(5), .number(2)])
        #expect(result.totals.map(\.value) == [.number(36), .number(9), .number(5)])
    }

    @Test func groupsSortedDescendingKeepEmptyLast() throws {
        let notes = [note("a.md", ["g": .text("a")]), note("b.md", ["g": .text("b")]), note("c.md")]
        let definition = try parseDefinition("type: table\ncolumns: [title]\ngroup: g desc")
        let result = definition.evaluateTable(notes, context: testContext)
        #expect(result.groups.map(\.key.displayText) == ["b", "a", ""])
    }

    @Test func totalsOfNothing() throws {
        let definition = try parseDefinition(
            "type: table\ncolumns: [title, price]\ntotals: price sum, price avg, price count, other sum")
        let result = definition.evaluateTable(
            [note("a.md", ["price": .text("lots")]), note("b.md")], context: testContext)
        #expect(result.totals.map(\.value) == [.empty, .empty, .number(1), .empty])
        let none = definition.evaluateTable([], context: testContext)
        #expect(none.rowCount == 0 && none.rows.isEmpty)
        #expect(none.totals.map(\.value) == [.empty, .empty, .number(0), .empty])
    }

    @Test func columnTypesAreInferredOrSet() throws {
        let notes = [
            note(
                "a.md",
                [
                    "n": .number(1), "m": .number(1), "d": .date(ViewDate(day: day(2026, 1, 1))),
                    "t": .list([.text("x")]),
                ]),
            note("b.md", ["n": .number(2), "m": .text("two"), "d": .empty]),
        ]
        let definition = try parseDefinition("type: table\ncolumns: [n, m, d, t, none, n2:number]")
        let types = definition.evaluateTable(notes, context: testContext).columns.map(\.type)
        #expect(types == [.number, .text, .date, .list, .text, .number])
    }

    @Test func builtInColumns() throws {
        let item = note(
            "Projects/Kolo.md", title: "Kolo", ["created": .date(ViewDate(day: day(2026, 11, 2)))], tags: ["kolo"],
            open: 2, total: 5, backlinks: 3, modified: 1_796_900_000)  // 2026-12-10 11:33 UTC
        let definition = try parseDefinition(
            "type: table\ncolumns: [title, path, created, modified, size, tags, tasks, tasks-total, links]")
        let cells = definition.evaluateTable([item], context: testContext).rows[0].cells
        #expect(cells[0] == .text("Kolo"))
        #expect(cells[1] == .text("Projects/Kolo.md"))
        #expect(cells[2] == .date(ViewDate(day: day(2026, 11, 2))))
        if case .date(let modified) = cells[3] {
            #expect(modified.day == day(2026, 12, 10))
        } else {
            Issue.record("modified is not a date")
        }
        #expect(cells[4] == .number(100))
        #expect(cells[5] == .list([.text("kolo")]))
        #expect(cells[6...8] == [.number(2), .number(5), .number(3)])
    }

    @Test func modifiedFollowsTheTimeZoneOfTheContext() throws {
        let item = note("a.md", modified: 1_796_860_000)  // 2026-12-09 23:46:40 UTC
        let definition = try parseDefinition("type: table\ncolumns: [modified]")
        let prague = ViewContext(today: referenceToday, timeZone: TimeZone(secondsFromGMT: 3600)!)
        guard case .date(let local) = definition.evaluateTable([item], context: prague).rows[0].cells[0],
            case .date(let universal) = definition.evaluateTable([item], context: testContext).rows[0].cells[0]
        else {
            Issue.record("not dates")
            return
        }
        #expect(universal.day == day(2026, 12, 9))
        #expect(local.day == day(2026, 12, 10))
    }

    @Test func aTableWithoutColumnsShowsTitleAndModified() throws {
        let result = try parseDefinition("type: table").evaluateTable([note("a.md")], context: testContext)
        #expect(result.columns.map(\.name) == ["title", "modified"])
    }

    @Test func unicodeValuesSortAndGroup() throws {
        let notes = ["Šíp", "čaj", "Zebra", "Ahoj", "ďábel", "Čaj"].enumerated().map {
            note("\($0.offset).md", title: $0.element, ["k": .text($0.element)])
        }
        let result = try parseDefinition("type: table\ncolumns: [title]\nsort: title").evaluateTable(
            notes, context: testContext)
        #expect(result.rows.map(\.title) == ["Ahoj", "Čaj", "čaj", "ďábel", "Šíp", "Zebra"])
    }

    // MARK: Over the index

    @Test func projectsTableFromTheFixtureVault() async throws {
        let env = try TestVault()
        let engine = try await env.engine()
        let definition = try parseDefinition(
            """
            type: table
            source: folder:Projects
            columns: [title, status, area, price:number, due]
            filter: status != done
            sort: due, title
            """)
        guard case .table(let result) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        #expect(
            result.rows.map(\.title) == ["Kolo", "Zahrada", "Bez stavu", "Starý nápad", "Text v uvozovkách", "Web"])
        let kolo = result.rows[0].cells
        #expect(
            kolo == [
                .text("Kolo"), .text("idea"), .text("sport"), .number(450.5), .date(ViewDate(day: day(2026, 12, 15))),
            ])
        let web = try #require(result.rows.last).cells
        #expect(web[3] == .empty && web[4] == .empty)  // no `price`, and `due:` without a value
        #expect(result.columns.map(\.type) == [.text, .text, .text, .number, .date])
        let quoted = try #require(result.rows.first { $0.title == "Text v uvozovkách" }).cells
        #expect(quoted[1] == .text("active") && quoted[2] == .text("dům"))
    }

    @Test func groupsAndTotalsOverTheIndex() async throws {
        let env = try TestVault()
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: table\nsource: folder:Projects\ncolumns: [title, area, price]\ngroup: area\ntotals: price sum, price avg"
        )
        guard case .table(let result) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        #expect(result.groups.map(\.key.displayText) == ["dům", "práce", "sport", ""])
        #expect(result.groups.map(\.rows.count) == [3, 1, 2, 1])
        #expect(result.totals.map(\.value) == [.number(31749.5), .number(31749.5 / 5)])
        #expect(result.rowCount == 7)
    }

    @Test func sourceCombinesFolderAndTags() async throws {
        let env = try TestVault()
        let engine = try await env.engine()
        func titles(_ block: String) async throws -> [String] {
            guard case .table(let result) = try await engine.evaluate(try parseDefinition(block)) else { return [] }
            return result.rows.map(\.title)
        }
        #expect(try await titles("type: table\nsource: tag:kolo\ncolumns: [title]") == ["Kolo"])
        #expect(try await titles("type: table\nsource: [folder:Projects, tag:dům]\ncolumns: [title]") == ["Zahrada"])
        #expect(try await titles("type: table\nsource: [folder:Tasks, tag:dům]\ncolumns: [title]").isEmpty)
        #expect(try await titles("type: table\nsource: tag:neexistuje\ncolumns: [title]").isEmpty)
        let nested = try await titles("type: table\nsource: folder:Projects\ncolumns: [title]")
        #expect(nested.contains("Starý nápad"))
        let flat = try await titles("type: table\nsource: folder:Projects\nsubfolders: no\ncolumns: [title]")
        #expect(!flat.contains("Starý nápad") && flat.count == nested.count - 1)
        #expect(try await titles("type: table\nsource: folder:Projects/Archiv\ncolumns: [title]") == ["Starý nápad"])
        #expect(try await titles("type: table\nsource: folder:Nic\ncolumns: [title]").isEmpty)
    }

    @Test func tagsTasksAndBacklinksColumns() async throws {
        let env = try TestVault()
        try env.write("Notes/Odkaz.md", "# Odkaz\n\nViz [[Zahrada]] a [[Zahrada]].\n")
        try env.write("Notes/Odkaz 2.md", "# Odkaz 2\n\nViz [[Zahrada]].\n")
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: table\nsource: folder:Projects\ncolumns: [title, tags, links, tasks]\nsort: title")
        guard case .table(let result) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        let garden = try #require(result.rows.first { $0.title == "Zahrada" }).cells
        #expect(garden[1] == .list([.text("dům"), .text("zahrada")]))
        #expect(garden[2] == .number(2))  // two notes link here (one of them twice)
        let plan = try await engine.evaluate(
            try parseDefinition("type: table\nsource: folder:Tasks\ncolumns: [title, tasks, tasks-total]"))
        guard case .table(let tasks) = plan else {
            Issue.record("not a table")
            return
        }
        #expect(tasks.rows[0].cells == [.text("Plán"), .number(8), .number(10)])
    }

    @Test func aNoteWithoutFrontmatterHasEmptyProperties() async throws {
        let env = try TestVault()
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: table\nsource: folder:Notes\ncolumns: [title, status]\nfilter: status is empty")
        guard case .table(let result) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        #expect(result.rows.map(\.title).contains("Bez frontmatteru"))
    }
}
