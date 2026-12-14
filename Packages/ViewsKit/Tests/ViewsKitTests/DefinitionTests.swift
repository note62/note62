import Foundation
import Testing

@testable import ViewsKit

@Suite struct DefinitionTests {
    private func failure(_ block: String) -> ViewDefinitionError? {
        if case .failure(let error) = ViewDefinition.parse(block: block) { return error }
        return nil
    }

    // MARK: Valid definitions

    @Test func parsesTheExampleOfTheDocs() throws {
        let definition = try parseDefinition(
            """
            type: table
            source: folder:Projects
            columns: [title, status, area, modified]
            filter: status != done
            sort: modified desc
            """)
        #expect(definition.source == ViewSource(folder: "Projects"))
        #expect(definition.filters == [ViewFilter(field: "status", condition: .notEquals("done"))])
        #expect(definition.sort == [ViewSort(column: "modified", direction: .descending)])
        guard case .table(let table) = definition.layout else {
            Issue.record("not a table")
            return
        }
        #expect(table.columns.map(\.name) == ["title", "status", "area", "modified"])
        #expect(table.columns.allSatisfy { $0.type == nil })
    }

    @Test func parsesATableWithEverything() throws {
        let definition = try parseDefinition(
            """
            # a comment
            type: Table
            source: [folder:Projects/, tag:#kolo, tag:servis]
            subfolders: no
            columns: title, price:number, "due date":date, tags:list
            filter: status = active and price >= 100
            filter: due in last 7 days
            sort: area, price desc
            group: area desc
            totals: price sum, price avg, title count
            limit: 20
            """)
        #expect(
            definition.source == ViewSource(folder: "Projects", includesSubfolders: false, tags: ["kolo", "servis"]))
        #expect(definition.filters.count == 3)
        #expect(definition.filters[1] == ViewFilter(field: "price", condition: .greaterOrEqual("100")))
        #expect(definition.filters[2] == ViewFilter(field: "due", condition: .withinLastDays(7)))
        #expect(definition.limit == 20)
        guard case .table(let table) = definition.layout else {
            Issue.record("not a table")
            return
        }
        #expect(table.columns.map(\.name) == ["title", "price", "due date", "tags"])
        #expect(table.columns.map(\.type) == [nil, .number, .date, .list])
        #expect(table.group == ViewSort(column: "area", direction: .descending))
        #expect(table.totals.map(\.operation) == [.sum, .average, .count])
    }

    @Test func parsesKanbanAndCalendar() throws {
        let notes = try parseDefinition(
            "type: kanban\nby: status\nlanes: [idea, active, done]\nwip: 3\nsource: tag:projekt")
        guard case .kanban(let board) = notes.layout else {
            Issue.record("not a kanban")
            return
        }
        #expect(board.items == .notes)
        #expect(board.by == .property("status"))
        #expect(board.lanes == ["idea", "active", "done"])
        #expect(board.wip == 3)

        let tasks = try parseDefinition("type: kanban\nitems: tasks")
        guard case .kanban(let state) = tasks.layout else {
            Issue.record("not a kanban")
            return
        }
        #expect(state.by == .state)

        let tagged = try parseDefinition("type: kanban\nitems: tasks\nby: tag\nlanes: [k-udělání, čeká]")
        guard case .kanban(let tags) = tagged.layout else {
            Issue.record("not a kanban")
            return
        }
        #expect(tags.by == .tag)
        #expect(tags.lanes == ["k-udělání", "čeká"])

        let calendar = try parseDefinition("type: calendar\nsource: folder:Tasks\ndaily: Daily")
        #expect(calendar.layout == .calendar(CalendarLayout(dailyFolder: "Daily")))
    }

    @Test func czechOperatorsAndConjunction() throws {
        let definition = try parseDefinition(
            "type: table\nfilter: poznámka obsahuje kolo A ZÁROVEŇ status je prázdné a zároveň "
                + "due za posledních 30 dní a zároveň area není prázdné"
        )
        #expect(
            definition.filters == [
                ViewFilter(field: "poznámka", condition: .contains("kolo")),
                ViewFilter(field: "status", condition: .isEmpty),
                ViewFilter(field: "due", condition: .withinLastDays(30)),
                ViewFilter(field: "area", condition: .isNotEmpty),
            ])
    }

    @Test func quotedValuesMayContainSeparators() throws {
        let definition = try parseDefinition(
            #"type: table"# + "\n" + #"filter: title = "Rock and roll, ""# + " and note contains \"a \\\"b\\\"\"")
        #expect(definition.filters.count == 2)
        #expect(definition.filters[0].condition == .equals("Rock and roll, "))
        #expect(definition.filters[1].condition == .contains("a \"b\""))
    }

    @Test func unicodeKeysValuesAndFolders() throws {
        let definition = try parseDefinition(
            "type: table\nsource: [folder:Složka/Ěščř, tag:žluťoučký]\ncolumns: [název, čeká]\nfilter: čeká = kůň")
        #expect(definition.source.folder == "Složka/Ěščř")
        #expect(definition.source.tags == ["žluťoučký"])
        #expect(definition.filters == [ViewFilter(field: "čeká", condition: .equals("kůň"))])
    }

    @Test func rendersAndParsesBackToTheSameDefinition() throws {
        let blocks = [
            "type: table\nsource: folder:Projects, tag:kolo\nsubfolders: no\n"
                + "filter: status != done and price >= 100 and due in last 7 days\nsort: area, price desc\nlimit: 5\n"
                + "columns: [title, price:number, \"a, b\"]\ngroup: area\ntotals: price sum",
            "type: kanban\nitems: tasks\nby: tag\nlanes: [k-udělání, čeká]\nwip: 4\nfilter: priority >= 2",
            "type: kanban\nby: status\nlanes: [idea, active]\nsource: folder:\"My, folder\"",
            "type: calendar\nsource: folder:Tasks\nfilter: state != cancelled\ndaily: Daily",
            "type: table",
        ]
        for block in blocks {
            let definition = try parseDefinition(block)
            let again = try parseDefinition(definition.blockText)
            #expect(again == definition, "\(block)")
            #expect(definition.fencedBlock.hasPrefix("```view\n"))
        }
        let tricky = ViewDefinition(
            filters: [
                ViewFilter(field: "a", condition: .equals("x and y")),
                ViewFilter(field: "b", condition: .contains("\"q\"")),
                ViewFilter(field: "c", condition: .equals("")),
            ], layout: .table(TableLayout(columns: [ViewColumn(name: "[x]"), ViewColumn(name: "a,b", type: .text)])))
        #expect(try parseDefinition(tricky.blockText) == tricky)
    }

    // MARK: Errors

    @Test func reportsWherePartsAreWrong() throws {
        #expect(failure("")?.kind == .missingKey("type"))
        #expect(failure("source: folder:A")?.kind == .missingKey("type"))
        #expect(failure("type: table\nnonsense")?.kind == .malformedLine)
        #expect(failure("type: table\n: x")?.kind == .malformedLine)
        let unknown = failure("type: table\nbarva: modrá")
        #expect(unknown?.kind == .unknownKey("barva"))
        #expect(unknown?.line == 2 && unknown?.column == 1)
        let duplicate = failure("type: table\nsort: a\nsort: b")
        #expect(duplicate?.kind == .duplicateKey("sort"))
        #expect(duplicate?.line == 3)
        #expect(failure("type: table\ncolumns:")?.kind == .emptyValue(key: "columns"))
        #expect(failure("type: kanban\ncolumns: [a]\nby: x")?.kind == .keyNotAllowed(key: "columns", type: "kanban"))
        #expect(failure("type: table\nby: x")?.kind == .keyNotAllowed(key: "by", type: "table"))
        #expect(failure("type: calendar\nsort: a")?.kind == .keyNotAllowed(key: "sort", type: "calendar"))
        #expect(failure("type: kanban")?.kind == .missingKey("by"))
        #expect(failure("type: kanban\nitems: tasks\nby: tag")?.kind == .missingKey("lanes"))
    }

    @Test func errorsInValuesPointAtTheOffendingItem() throws {
        let type = try #require(failure("type: gantt"))
        #expect(type.line == 1 && type.column == 7)

        let source = try #require(failure("type: table\nsource: [folder:A, foo:b]"))
        #expect(source.line == 2)
        #expect(source.column == 20)  // `foo:b`
        if case .invalidValue(let key, _) = source.kind { #expect(key == "source") } else { Issue.record("wrong kind") }

        let column = try #require(failure("type: table\ncolumns: [title, price:money]"))
        #expect(column.line == 2 && column.column == 18)

        let filter = try #require(failure("type: table\nfilter: status = a and price ~ 3"))
        #expect(filter.line == 2)
        #expect(filter.column == 30)  // the `~`

        let missing = try #require(failure("type: table\nfilter: status ="))
        #expect(missing.line == 2)

        let sort = try #require(failure("type: table\nsort: a sideways"))
        #expect(sort.line == 2 && sort.column == 7)

        let unclosed = try #require(failure("type: table\ncolumns: [a, b"))
        #expect(unclosed.column == 10)

        let days = try #require(failure("type: table\nfilter: due in last 0 days"))
        #expect(days.line == 2)

        for bad in [
            "type: table\nlimit: 0", "type: table\nlimit: x", "type: table\nsubfolders: maybe",
            "type: table\nsource: folder:", "type: table\ngroup: a, b", "type: table\ntotals: price median",
            "type: table\ncolumns: [a, a]", "type: kanban\nitems: bugs\nby: x", "type: kanban\nitems: tasks\nby: color",
            "type: kanban\nitems: tasks\nlanes: [open, nonsense]", "type: kanban\nby: a\nwip: -1",
            "type: table\nfilter: a = \"unterminated",
        ] {
            #expect(failure(bad) != nil, "\(bad)")
        }
    }

    @Test func descriptionHasThePosition() throws {
        let error = try #require(failure("type: table\nbarva: modrá"))
        #expect(error.description == "2:1: unknown key `barva`")
    }

    @Test func neverCrashesOnGarbage() {
        let garbage = [
            "\u{0}", "type", "type:", ":::", "type: table\nfilter: ===", "type: table\nfilter: \u{FEFF}a = b",
            "type: table\ncolumns: [[[[",
            "type: table\nsource: \"", String(repeating: "a: b\n", count: 10_000),
            "type: table\nfilter: " + String(repeating: "a = b and ", count: 2_000) + "c = d",
            "type: table\r\nsource: folder:A\r\n",
        ]
        for text in garbage { _ = ViewDefinition.parse(block: text) }
    }

    // MARK: Blocks in notes

    @Test func findsViewBlocksWithTheirLines() throws {
        let note = """
            # Pohledy

            ```view
            type: table
            ```

            ```tasks
            view: today
            ```

            ~~~view
            type: kanban
            by: status
            ~~~
            """
        let blocks = ViewBlock.find(in: note)
        #expect(blocks.count == 2)
        #expect(blocks[0].startLine == 2 && blocks[0].endLine == 4)
        #expect(blocks[1].startLine == 10 && blocks[1].endLine == 13)
        #expect(try blocks[1].definition.get().layout.typeName == "kanban")
    }

    @Test func ignoresExamplesInLongerFencesAndCode() {
        let note = "````markdown\n```view\ntype: table\n```\n````\n\n```swift\n```view\n```\n"
        #expect(ViewBlock.find(in: note).isEmpty)
    }

    @Test func anUnclosedBlockRunsToTheEnd() throws {
        let blocks = ViewBlock.find(in: "text\n```view\ntype: table\nsource: folder:A")
        #expect(blocks.count == 1)
        #expect(blocks[0].startLine == 1 && blocks[0].endLine == 3)
        #expect(try blocks[0].definition.get().source.folder == "A")
    }

    @Test func blockErrorsAreRelativeToTheBody() {
        let blocks = ViewBlock.find(in: "a\nb\n```view\ntype: table\nbarva: x\n```\n")
        #expect(blocks.count == 1)
        guard case .failure(let error) = blocks[0].definition else {
            Issue.record("expected an error")
            return
        }
        #expect(error.line == 2)  // note line = startLine + error.line = 2 + 2 (0-based 4)
        #expect(blocks[0].startLine + error.line == 4)
    }

    @Test func findsBlocksOfTheFixtureNote() throws {
        let text = try String(contentsOf: TestVault.fixture.appendingPathComponent("Notes/Pohledy.md"), encoding: .utf8)
        let blocks = ViewBlock.find(in: text)
        #expect(blocks.count == 6)
        #expect(blocks.prefix(4).allSatisfy { if case .success = $0.definition { true } else { false } })
        #expect(blocks.dropFirst(4).allSatisfy { if case .failure = $0.definition { true } else { false } })
    }

    @Test func parsesBlocksWithWindowsLineEndings() throws {
        let blocks = ViewBlock.find(in: "```view\r\ntype: table\r\nsource: folder:A\r\n```\r\n")
        #expect(blocks.count == 1)
        #expect(try blocks[0].definition.get().source.folder == "A")
    }

    @Test func operandsWithQuotesInTheMiddleAreQuoted() throws {
        let definition = try parseDefinition("type: table\nfilter: title = \"O'Reilly\" and status = active")
        #expect(definition.filters.count == 2)
        #expect(try parseDefinition(definition.blockText) == definition)
        let saved = SavedView(name: "Knihy", definition: definition)
        #expect(try saved.parsedDefinition().get() == definition)
        let quoted = ViewDefinition(
            filters: [
                ViewFilter(field: "a", condition: .equals("5\" screen")),
                ViewFilter(field: "b", condition: .equals("x")),
            ],
            layout: .table(TableLayout()))
        #expect(try parseDefinition(quoted.blockText) == quoted)
    }

    @Test func aBlockInAMultilineCommentIsNotAView() {
        let hidden = "a\n%%\n```view\ntype: table\n```\n%%\nb\n"
        #expect(ViewBlock.find(in: hidden).isEmpty)
        let both = hidden + "```view\ntype: kanban\nby: status\n```\n"
        let blocks = ViewBlock.find(in: both)
        #expect(blocks.count == 1 && blocks[0].startLine == 7)
        // A comment that is never closed is plain text, so the block is there.
        #expect(ViewBlock.find(in: "%%\n```view\ntype: table\n```\n").count == 1)
    }

    @Test func namesWithColonsAndApostrophesSurviveSerialization() throws {
        for block in [
            "type: table\ncolumns: [\"a:b\"]",
            "type: table\ncolumns: [\"cost:number\", \"due date\":date]",
            "type: kanban\nby: status\nlanes: [\"O'Reilly\", done]",
            "type: table\nsource: folder:\"O'Reilly, x\"\nsort: \"it's\"",
        ] {
            let definition = try parseDefinition(block)
            #expect(try parseDefinition(definition.blockText) == definition, "\(block)")
        }
        let column = try parseDefinition("type: table\ncolumns: [\"cost:number\"]")
        guard case .table(let table) = column.layout else { return }
        #expect(table.columns == [ViewColumn(name: "cost:number")])
        let lanes = try parseDefinition("type: kanban\nby: status\nlanes: [\"O'Reilly\", done]")
        guard case .kanban(let board) = lanes.layout else { return }
        #expect(board.lanes == ["O'Reilly", "done"])
    }

    @Test func lanesThatDifferOnlyInCaseOrNormalizationAreDuplicates() {
        for lanes in ["open, OPEN", "čeká, ČEKÁ", "c\u{030C}eka\u{0301}, čeká"] {
            let by = lanes.hasPrefix("open") ? "" : "by: tag\n"
            let result = ViewDefinition.parse(block: "type: kanban\nitems: tasks\n\(by)lanes: [\(lanes)]")
            #expect(throws: ViewDefinitionError.self) { try result.get() }
        }
        #expect(throws: ViewDefinitionError.self) {
            try ViewDefinition.parse(block: "type: kanban\nby: status\nlanes: [A, a]").get()
        }
    }

    @Test func namesWithSpacesAndOperatorsRoundTripInSortGroupTotalsAndFilters() throws {
        let definition = ViewDefinition(
            filters: [
                ViewFilter(field: "due date", condition: .greaterOrEqual("2026-12-01")),
                ViewFilter(field: "a=b", condition: .equals("x and y")),
            ],
            sort: [ViewSort(column: "due date", direction: .descending), ViewSort(column: "title")],
            layout: .table(
                TableLayout(
                    columns: [ViewColumn(name: "due date", type: .date)],
                    group: ViewSort(column: "my area"),
                    totals: [ViewTotal(column: "unit price", operation: .sum)])))
        #expect(try parseDefinition(definition.blockText) == definition)
        let written = try parseDefinition(
            "type: table\nsort: \"due date\" desc, title\nfilter: \"due date\" >= 2026-12-01\ntotals: \"a b\" count")
        #expect(written.sort == [ViewSort(column: "due date", direction: .descending), ViewSort(column: "title")])
        #expect(written.filters == [ViewFilter(field: "due date", condition: .greaterOrEqual("2026-12-01"))])
    }

    @Test func aQuoteInTheMiddleOfAValueIsPartOfIt() throws {
        let filters = try parseDefinition("type: table\nfilter: title = Jan's note and status = done").filters
        #expect(
            filters == [
                ViewFilter(field: "title", condition: .equals("Jan's note")),
                ViewFilter(field: "status", condition: .equals("done")),
            ])
        let lanes = try parseDefinition("type: kanban\nby: s\nlanes: [Don't, Won't, c]")
        guard case .kanban(let board) = lanes.layout else { return }
        #expect(board.lanes == ["Don't", "Won't", "c"])
        // A quote still opens at the start of a value and after `contains`.
        let quoted = try parseDefinition("type: table\nfilter: a = 'x and y' and b contains \"p and q\"").filters
        #expect(quoted.map(\.condition) == [.equals("x and y"), .contains("p and q")])
    }

    @Test func aConjunctionMayBeSeparatedByAnyWhitespace() throws {
        for text in [
            "a = 1\tand\tb = 2", "a = 1\u{00A0}and\u{00A0}b = 2", "a = 1  AND  b = 2", "a = 1 a\tzároveň\tb = 2",
        ] {
            #expect(try parseDefinition("type: table\nfilter: \(text)").filters.count == 2, "\(text)")
        }
    }

    @Test func valuesThatLookLikeConjunctionsAreQuotedWhenWritten() throws {
        let words = ["and", "and x", "x and", "x\tand\ty", "a zároveň", "\u{00A0}and", "AND"]
        for word in words {
            let definition = ViewDefinition(
                filters: [
                    ViewFilter(field: "x", condition: .equals(word)), ViewFilter(field: "y", condition: .equals("1")),
                    ViewFilter(field: "and", condition: .contains(word)),
                ], layout: .table(TableLayout()))
            #expect(try parseDefinition(definition.blockText) == definition, "\(word)")
        }
    }

    @Test func aHugeNumberOfDaysSaturates() throws {
        let huge = try parseDefinition("type: table\nfilter: due in last 99999999999999999999 days")
        #expect(huge.filters == [ViewFilter(field: "due", condition: .withinLastDays(Int.max))])
        let matches = { (condition: FilterCondition, text: String) in
            ViewFilter(field: "due", condition: condition)
                .matches(.date(ViewDate.parse(text)!), context: testContext)
        }
        #expect(matches(.withinLastDays(Int.max), "2026-12-09") && matches(.withinLastDays(Int.max), "0100-01-01"))
        #expect(!matches(.withinLastDays(Int.max), "2026-12-11"))  // not in the future
        #expect(matches(.withinLastDays(1_000_000), "2026-01-01") && !matches(.withinLastDays(2), "2026-12-08"))
    }

    // MARK: Views over tasks

    @Test func onlyBoardsOfTasksAndCalendarsAreViewsOverTasks() throws {
        #expect(try parseDefinition("type: kanban\nitems: tasks").isTaskView)
        #expect(try parseDefinition("type: calendar").isTaskView)
        #expect(try !parseDefinition("type: kanban\nitems: notes\nby: status").isTaskView)
        #expect(try !parseDefinition("type: table\ncolumns: [title, status]").isTaskView)
        #expect(try !parseDefinition("type: table\nsource: tag:úkoly").isTaskView)
    }
}
