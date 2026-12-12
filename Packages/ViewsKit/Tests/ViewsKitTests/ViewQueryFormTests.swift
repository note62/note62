import Foundation
import Testing

@testable import ViewsKit

/// What the visual editor of a view can hold of a text, and that a change of it goes back to the same text.
@Suite struct ViewQueryFormTests {
    private func visual(_ text: String) throws -> ViewDefinition {
        guard case .visual(let definition) = ViewQueryForm.analyze(text) else {
            throw ViewEditError.unknownLane("not visual: \(text)")
        }
        return definition
    }

    @Test func aCanonicalTextGoesToTheModelAndBackUnchanged() throws {
        let texts = [
            "type: table\nsource: folder:Projects, tag:kolo\nsubfolders: no\nfilter: status != done and price >= 10\n"
                + "sort: due, price desc\nlimit: 20\ncolumns: [title, status, due]\ngroup: status",
            "type: kanban\nitems: notes\nby: status\nlanes: [idea, active, done]\nwip: 3",
            "type: kanban\nsource: tag:work\nfilter: due in last 7 days\nitems: tasks\nby: state\nlanes: [open, done]",
            "type: kanban\nitems: tasks\nby: tag\nlanes: [k-udělání, čeká]",
            "type: calendar\nsource: folder:Tasks\nfilter: title contains a, b\ndaily: Daily",
            "type: table",
        ]
        for text in texts {
            let definition = try visual(text)
            #expect(definition.blockText == text)
            // The editor writes the definition and reads it back as the same definition.
            #expect(try ViewQueryForm.commit(definition).get() == definition)
        }
    }

    @Test func aTextWithAnotherWritingGivesTheSameDefinitionAsTheCanonicalOne() throws {
        let definition = try visual("type: table\nsource: [folder:P, tag:a]\nfilter: status != done\nsort: due desc")
        let other = try visual("type: Table\n\nfilter: status != done\nsource: folder:P, tag:a\nsort: due desc\n")
        #expect(definition == other)
    }

    @Test func aCommentKeepsTheTextOnTextOnly() {
        let form = ViewQueryForm.analyze("# my projects\ntype: table\nsource: folder:P")
        guard case .textOnly(let definition, let reasons) = form else {
            Issue.record("expected text only")
            return
        }
        #expect(reasons == [.comment])
        #expect(definition.source.folder == "P")
        #expect(ViewQueryForm.hasComment("type: table\n  \t# later"))
        #expect(!ViewQueryForm.hasComment("type: table\nfilter: title contains \"#x\""))
    }

    @Test func partsTheEditorHasNoControlForKeepTheTextOnTextOnly() {
        let cases: [(String, [TextOnlyReason])] = [
            ("type: table\ncolumns: [title, price:number]", [.columnTypes]),
            ("type: table\ncolumns: [title, price]\ntotals: price sum", [.totals]),
            ("type: table\ncolumns: [title, price:number]\ntotals: price sum", [.columnTypes, .totals]),
            ("type: kanban\nitems: notes\nby: status\nlanes: [\"a, b\", c]", [.laneName]),
            ("# c\ntype: table\ntotals: price sum", [.comment, .totals]),
        ]
        for (text, expected) in cases {
            guard case .textOnly(_, let reasons) = ViewQueryForm.analyze(text) else {
                Issue.record("expected text only: \(text)")
                continue
            }
            #expect(reasons == expected)
        }
    }

    @Test func aTextThatIsNotADefinitionIsInvalidWithItsPosition() {
        guard case .invalid(let error) = ViewQueryForm.analyze("type: table\nsort") else {
            Issue.record("expected invalid")
            return
        }
        #expect(error.line == 2)
        guard case .invalid = ViewQueryForm.analyze("type: kanban\nitems: notes") else {
            Issue.record("a board of notes needs `by`")
            return
        }
    }

    @Test func aChangeThatMakesTheDefinitionInvalidIsRefused() throws {
        var definition = try visual("type: kanban\nitems: tasks\nby: state")
        definition.layout = .kanban(KanbanLayout(items: .tasks, by: .tag))
        guard case .failure(let error) = ViewQueryForm.commit(definition) else {
            Issue.record("tag boards need lanes")
            return
        }
        #expect(error.kind == .missingKey("lanes"))

        var table = try visual("type: table")
        table.limit = 0
        guard case .failure = ViewQueryForm.commit(table) else {
            Issue.record("a limit must be positive")
            return
        }
        var sorted = try visual("type: calendar")
        sorted.sort = [ViewSort(column: "due")]
        guard case .failure = ViewQueryForm.commit(sorted) else {
            Issue.record("a calendar has nothing to sort")
            return
        }
    }

    @Test func aCommittedDefinitionHasTheNamesNormalizedAsTheTextReadsThem() throws {
        var definition = try visual("type: table")
        definition.source = ViewSource(folder: "A//B/", tags: ["#kolo"])
        let committed = try ViewQueryForm.commit(definition).get()
        #expect(committed.source.folder == "A/B")
        #expect(committed.source.tags == ["kolo"])
    }

    @Test func filterConditionsKeepOperatorAndOperand() throws {
        for filterOperator in FilterOperator.allCases {
            let operand = filterOperator == .withinLastDays ? "7" : "x y"
            let condition = try #require(FilterCondition(filterOperator, operand: operand))
            #expect(condition.filterOperator == filterOperator)
            #expect(condition.operand == (filterOperator.hasOperand ? operand : ""))
            var definition = try visual("type: table")
            definition.filters = [ViewFilter(field: "status", condition: condition)]
            #expect(try ViewQueryForm.commit(definition).get() == definition)
        }
        #expect(FilterCondition(.withinLastDays, operand: "abc") == nil)
    }
}
