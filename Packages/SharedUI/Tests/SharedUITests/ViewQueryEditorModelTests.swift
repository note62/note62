import Foundation
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

/// A pause that lasts until the test opens it, so that no test waits for real time.
private final class PauseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var waits = 0

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            waits += 1
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiting.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let all = waiting
        waiting = []
        lock.unlock()
        all.forEach { $0.resume() }
    }
}

@MainActor
private func editor(_ text: String, gate: PauseGate? = nil) async throws -> (ViewQueryEditorModel, TempFolder) {
    let folder = try TempFolder()
    try folder.write("P/Zahrada.md", "---\nstatus: active\nprice: 10\n---\n# Zahrada\n")
    try folder.write("P/Kolo.md", "---\nstatus: idea\nprice: 5\n---\n# Kolo\n")
    let session = try await makeIndexedSession(folder)
    guard case .success(let definition) = ViewDefinition.parse(block: text) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let panel = ViewPanelModel(vault: session.vault, index: session.index, definition: definition, now: session.now)
    await panel.reload()
    let model =
        gate.map { gate in ViewQueryEditorModel(panel: panel, sleep: { _ in await gate.wait() }) }
        ?? ViewQueryEditorModel(panel: panel, sleep: { _ in })
    return (model, folder)
}

@MainActor
private func titles(_ panel: ViewPanelModel) -> [String] {
    if case .table(let table)? = panel.result { return table.rows.map(\.title) }
    return []
}

@MainActor
@Suite struct ViewQueryEditorModelTests {
    @Test func aChangeOfTheVisualEditorShowsInTheTextAndInTheView() async throws {
        let (model, _) = try await editor("type: table\nsource: folder:P\ncolumns: [title, status]\nsort: title")
        #expect(titles(model.panel) == ["Kolo", "Zahrada"])
        await model.edit { $0.filters = [ViewFilter(field: "status", condition: .equals("active"))] }
        #expect(model.text.contains("filter: status = active"))
        #expect(model.panel.definitionText == model.text)
        #expect(titles(model.panel) == ["Zahrada"])
        await model.edit { $0.sort = [ViewSort(column: "title", direction: .descending)] }
        #expect(model.text.contains("sort: title desc"))
    }

    @Test func aChangeOfTheTextShowsInTheVisualEditorAndInTheView() async throws {
        let (model, _) = try await editor("type: table\nsource: folder:P\ncolumns: [title, status]\nsort: title")
        model.setText("type: table\nsource: folder:P\nfilter: status = idea\ncolumns: [title]")
        await model.settle()
        #expect(model.editableDefinition?.filters == [ViewFilter(field: "status", condition: .equals("idea"))])
        #expect(model.panel.definition == model.editableDefinition)
        #expect(titles(model.panel) == ["Kolo"])
    }

    @Test func anInvalidTextKeepsTheViewAndTurnsTheVisualEditorOff() async throws {
        let (model, _) = try await editor("type: table\nsource: folder:P\ncolumns: [title]")
        let before = model.panel.definition
        model.setText("type: table\nsource: folder:P\nfilter: status =")
        await model.settle()
        #expect(model.textError != nil)
        #expect(model.editableDefinition == nil)
        #expect(model.panel.definition == before)
        // The editor refuses to change what it cannot read.
        await model.edit { $0.limit = 1 }
        #expect(model.text == "type: table\nsource: folder:P\nfilter: status =")
        // A text that is valid again turns it back on.
        model.setText("type: table\nsource: folder:P\nlimit: 1")
        await model.settle()
        #expect(model.textError == nil)
        #expect(model.editableDefinition?.limit == 1)
    }

    @Test func aDefinitionTheEditorCannotHoldStaysTextOnlyAndIsNotRewritten() async throws {
        let text = "# note to self\ntype: table\nsource: folder:P\ncolumns: [title, price:number]\ntotals: price sum"
        let (model, _) = try await editor("type: table")
        model.setText(text)
        await model.settle()
        #expect(model.editableDefinition == nil)
        #expect(model.textOnlyReasons == [.comment, .columnTypes, .totals])
        // The view follows the text, the editor does not touch it.
        #expect(model.panel.definition.source.folder == "P")
        await model.edit { $0.limit = 1 }
        #expect(model.text == text)
        #expect(model.panel.definition.limit == nil)
    }

    @Test func aRefusedChangeLeavesTheTextAndSaysWhy() async throws {
        let (model, _) = try await editor("type: kanban\nitems: tasks\nby: state")
        let text = model.text
        await model.edit { $0.layout = .kanban(KanbanLayout(items: .tasks, by: .tag)) }
        #expect(model.text == text)
        #expect(model.rejection?.kind == .missingKey("lanes"))
        await model.edit { $0.layout = .kanban(KanbanLayout(items: .tasks, by: .tag, lanes: ["a"])) }
        #expect(model.rejection == nil)
        #expect(model.text.contains("by: tag"))
    }

    @Test func theTextOfAnUntouchedViewIsItsCanonicalDefinition() async throws {
        let text = "type: kanban\nsource: folder:P\nitems: notes\nby: status\nlanes: [idea, active]\nwip: 2"
        let (model, _) = try await editor(text)
        #expect(model.text == text)
        #expect(model.editableDefinition == model.panel.definition)
        // Setting the same definition again changes nothing and does not evaluate the view again.
        let count = model.panel.reloadCount
        await model.edit { $0.limit = nil }
        #expect(model.panel.reloadCount == count)
    }

    @Test func aTextWrittenAnotherWayIsNotRewrittenUntilTheUserConverts() async throws {
        let (model, _) = try await editor("type: table\nsource: folder:P\ncolumns: [title]")
        let other = "type: Table\n\ncolumns: [title]\nsource: [folder:P]\n"
        model.setText(other)
        await model.settle()
        #expect(model.editableDefinition == nil && model.canConvert)
        #expect(model.shownDefinition.source.folder == "P")
        // The controls are off, so nothing rewrites it.
        let refused = await model.edit { $0.limit = 1 }
        #expect(!refused && model.text == other)
        await model.convertToEditorForm()
        #expect(model.text == "type: table\nsource: folder:P\ncolumns: [title]")
        #expect(model.editableDefinition != nil && model.panel.sourceText == model.text)
        let accepted = await model.edit { $0.limit = 1 }
        #expect(accepted && model.text.hasSuffix("limit: 1\ncolumns: [title]"))
    }

    @Test func theViewFollowsTheTextOnlyAfterAPauseInTyping() async throws {
        let gate = PauseGate()
        let (model, _) = try await editor("type: table\nsource: folder:P\ncolumns: [title]", gate: gate)
        let count = model.panel.reloadCount
        model.setText("type: table\nsource: folder:P\nlimit: 1")
        model.setText("type: table\nsource: folder:P\nlimit: 2")
        model.setText("type: table\nsource: folder:P\nlimit: 3")
        // The text and the controls follow at once, the view does not.
        #expect(model.editableDefinition?.limit == 3)
        #expect(model.panel.definition.limit == nil && model.panel.reloadCount == count)
        gate.open()
        await model.settle()
        // Only the last text was applied: one evaluation, not three.
        #expect(model.panel.definition.limit == 3)
        #expect(model.panel.reloadCount == count + 1)
    }

    @Test func theTextSurvivesClosingTheEditor() async throws {
        let (model, _) = try await editor("type: table\nsource: folder:P")
        let commented = "# mine\ntype: table\nsource: folder:P\nlimit: 2"
        model.setText(commented)
        await model.settle()
        #expect(ViewQueryEditorModel(panel: model.panel).text == commented)
        // Also a text that is not valid yet; the view keeps the last valid definition.
        model.setText("type: table\nlimit:")
        let reopened = ViewQueryEditorModel(panel: model.panel)
        #expect(reopened.text == "type: table\nlimit:" && reopened.textError != nil)
        #expect(reopened.shownDefinition == model.panel.definition)
    }

    @Test func aColumnNameWithAColonIsRefusedWithANotice() async throws {
        let (model, _) = try await editor("type: table\ncolumns: [title]")
        let refused = await model.addColumn(named: "price:number")
        #expect(!refused && model.notice == .columnNameHasColon && model.text == "type: table\ncolumns: [title]")
        let accepted = await model.addColumn(named: "price")
        #expect(accepted && model.notice == nil && model.text == "type: table\ncolumns: [title, price]")
    }

    @Test func aChangeOfTheControlsCancelsTheOlderTextThatWasWaiting() async throws {
        let gate = PauseGate()
        let (model, _) = try await editor("type: table\nsource: folder:P", gate: gate)
        model.setText("type: table\nsource: folder:P\nlimit: 1")
        let count = model.panel.reloadCount
        await model.edit { $0.limit = 9 }
        gate.open()
        await model.settle()
        // The text that waited was not applied over the change that came after it.
        #expect(model.panel.definition.limit == 9 && model.text.hasSuffix("limit: 9"))
        #expect(model.panel.reloadCount == count + 1)
    }

    @Test func rowsKeepTheirIdentityWhenAnotherOneIsRemoved() async throws {
        let (model, _) = try await editor("type: table\nfilter: a = 1 and b = 2 and c = 3")
        let ids = model.filterIDs
        #expect(ids.count == 3 && Set(ids).count == 3)
        await model.removeFilter(at: 1)
        #expect(model.filterIDs == [ids[0], ids[2]])
        await model.addFilter(ViewFilter(field: "d", condition: .isNotEmpty))
        #expect(model.filterIDs.count == 3 && Array(model.filterIDs.prefix(2)) == [ids[0], ids[2]])
    }

    @Test func aTextOfABlockKeepsItsCommentsInTheModelOfTheView() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let text = "# mine\ntype: table\nlimit: 2"
        #expect(session.openNewView(definition: text) == nil)
        #expect(session.openView?.sourceText == text)
    }

    @Test func aBoardOfTasksByTagTakesItsLanesFromTheTagsOfTheCards() async throws {
        let folder = try TempFolder()
        try folder.write("T.md", "# T\n\n- [ ] One #alpha\n- [ ] Two #alpha #beta\n- [ ] Three\n")
        let session = try await makeIndexedSession(folder)
        guard case .success(let definition) = ViewDefinition.parse(block: "type: kanban\nitems: tasks\nby: state")
        else { return }
        let panel = ViewPanelModel(vault: session.vault, index: session.index, definition: definition, now: session.now)
        await panel.reload()
        let model = ViewQueryEditorModel(panel: panel, sleep: { _ in })
        let accepted = await model.groupBoardByTag()
        #expect(accepted && model.rejection == nil)
        #expect(model.text == "type: kanban\nitems: tasks\nby: tag\nlanes: [alpha, beta]")
        #expect(panel.definition.blockText == model.text)
    }

    @Test func tagsThatDifferOnlyInTheCaseAreOneTagWhenTheLanesAreMade() async throws {
        let folder = try TempFolder()
        // "Alpha" and "alpha" are 3 cards together, more than any of the seven others.
        var text = "# T\n\n- [ ] One #Alpha\n- [ ] Two #alpha\n- [ ] Three #ALPHA\n"
        for name in ["b", "c", "d", "e", "f", "g"] { text += "- [ ] x #\(name)\n- [ ] y #\(name)\n" }
        try folder.write("T.md", text)
        let session = try await makeIndexedSession(folder)
        guard case .success(let definition) = ViewDefinition.parse(block: "type: kanban\nitems: tasks\nby: state")
        else { return }
        let panel = ViewPanelModel(vault: session.vault, index: session.index, definition: definition, now: session.now)
        await panel.reload()
        let model = ViewQueryEditorModel(panel: panel, sleep: { _ in })
        #expect(await model.groupBoardByTag())
        guard case .kanban(let board) = panel.definition.layout else {
            Issue.record("a board")
            return
        }
        // The tag of the three cards is there (once), and the six lanes are all different tags.
        #expect(board.lanes.count == 6)
        #expect(board.lanes.filter { $0.lowercased() == "alpha" }.count == 1)
        #expect(Set(board.lanes.map { $0.lowercased() }).count == 6)
    }

    @Test func choosingTheKindOfCardsTheBoardHasKeepsItsLanes() async throws {
        let (model, _) = try await editor("type: kanban\nitems: tasks\nby: tag\nlanes: [a, b]")
        let text = model.text
        #expect(await model.setCardKind(.tasks))
        #expect(model.text == text)
        #expect(await model.setCardKind(.notes))
        #expect(model.text != text)
        guard case .kanban(let board) = model.shownDefinition.layout else {
            Issue.record("a board")
            return
        }
        #expect(board.items == .notes && board.lanes.isEmpty)
    }

    @Test func aPauseOfAReplacedEditorDoesNotUndoTheNewerText() async throws {
        let gate = PauseGate()
        let (old, _) = try await editor("type: table\nlimit: 1", gate: gate)
        let panel = old.panel
        old.setText("type: table\nlimit: 2")
        // The editor is closed and another one opened; the text is edited there while the old pause still waits.
        let new = ViewQueryEditorModel(panel: panel, sleep: { _ in })
        new.setText("type: table\nlimit: 3")
        await new.settle()
        gate.open()
        await old.settle()
        #expect(panel.sourceText == "type: table\nlimit: 3")
        #expect(panel.definition.limit == 3)
    }

    @Test func choosingTheGroupingOfTheBoardItHasKeepsItsLanes() async throws {
        let (byState, _) = try await editor("type: kanban\nitems: tasks\nby: state\nlanes: [cancelled, open]")
        let stateText = byState.text
        #expect(await byState.setLaneGrouping(.state))
        #expect(byState.text == stateText)
        // A grouping by tag with lanes written by hand: choosing Tag again does not make them from the cards.
        let (byTag, _) = try await editor("type: kanban\nitems: tasks\nby: tag\nlanes: [zzz, yyy]")
        let tagText = byTag.text
        #expect(await byTag.setLaneGrouping(.tag))
        #expect(byTag.text == tagText)
        // Another grouping does change it.
        #expect(await byTag.setLaneGrouping(.state))
        #expect(byTag.text != tagText)
    }

    @Test func choosingTheOperatorAFilterHasChangesNothing() async throws {
        let (model, _) = try await editor("type: table\nfilter: status = active")
        let text = model.text
        let current = try #require(model.editableDefinition?.filters.first?.condition.filterOperator)
        #expect(await model.setFilterOperator(at: 0, to: current))
        #expect(model.text == text)
        #expect(await model.setFilterOperator(at: 0, to: .isNotEmpty))
        #expect(model.text != text)
        #expect(!(await model.setFilterOperator(at: 5, to: .isEmpty)))
    }

    @Test func aBoardWithoutTagsCannotBeGroupedByTagAndSaysSo() async throws {
        let (model, _) = try await editor("type: kanban\nitems: tasks\nby: state")
        let text = model.text
        let accepted = await model.groupBoardByTag()
        #expect(!accepted && model.notice == .noTagsForLanes && model.text == text)
    }
}

@MainActor
@Suite struct CommittedFieldModelTests {
    @Test func aRefusedChangeShowsTheValueOfTheModelAgain() async {
        let field = CommittedFieldModel()
        field.valueChanged("a")
        field.draft = "bad"
        await field.commit { _ in false }
        #expect(field.draft == "a")
    }

    @Test func anAcceptedChangeShowsTheNewValueNotTheOldOne() async {
        let field = CommittedFieldModel()
        field.valueChanged("a")
        field.draft = "b"
        // The value of the model changes while the commit runs, and the field is told.
        await field.commit { text in
            field.valueChanged(text.uppercased())
            return true
        }
        #expect(field.draft == "B" && field.value == "B")
    }

    @Test func aDraftTheUserWentOnTypingIsKept() async {
        let field = CommittedFieldModel()
        field.valueChanged("a")
        field.draft = "b"
        await field.commit { _ in
            field.draft = "bc"
            return false
        }
        #expect(field.draft == "bc")
    }

    @Test func anUnchangedDraftIsNotCommitted() async {
        let field = CommittedFieldModel()
        field.valueChanged("a")
        var calls = 0
        await field.commit { _ in
            calls += 1
            return true
        }
        #expect(calls == 0)
    }

    @Test func returnAndLosingFocusTogetherCommitOnce() async {
        let field = CommittedFieldModel()
        field.valueChanged("a")
        field.draft = "b"
        var calls = 0
        let commit: (String) async -> Bool = { text in
            calls += 1
            // The answer comes later than the second trigger.
            await Task.yield()
            field.valueChanged(text)
            return true
        }
        let first = Task { await field.commit(commit) }
        let second = Task { await field.commit(commit) }
        await first.value
        await second.value
        #expect(calls == 1 && field.draft == "b")
    }

    @Test func aFieldThatAddsKeepsTheRefusedText() async {
        let field = CommittedFieldModel()
        field.valueChanged("")
        field.draft = "price:number"
        await field.commit(keepsRefused: true) { _ in false }
        #expect(field.draft == "price:number")
        field.draft = "price"
        await field.commit(keepsRefused: true) { _ in true }
        #expect(field.draft == "")
    }
}
