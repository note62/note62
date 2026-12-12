import Foundation
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

@MainActor
private func editor(_ text: String) async throws -> (ViewQueryEditorModel, TempFolder) {
    let folder = try TempFolder()
    try folder.write("P/Zahrada.md", "---\nstatus: active\nprice: 10\n---\n# Zahrada\n")
    try folder.write("P/Kolo.md", "---\nstatus: idea\nprice: 5\n---\n# Kolo\n")
    let session = try await makeIndexedSession(folder)
    guard case .success(let definition) = ViewDefinition.parse(block: text) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let panel = ViewPanelModel(vault: session.vault, index: session.index, definition: definition, now: session.now)
    await panel.reload()
    return (ViewQueryEditorModel(panel: panel), folder)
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
}
