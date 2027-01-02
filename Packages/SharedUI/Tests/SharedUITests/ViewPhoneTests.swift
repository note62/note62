import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

private let phone = PlatformAbilities(showsViews: true, previewsFiles: true, showsTabs: false)

@MainActor
private func phoneSession(_ folder: TempFolder) async throws -> VaultSession {
    try folder.write("Zahrada.md", "---\nstatus: idea\n---\n# Zahrada\n")
    try folder.write("Plan.md", "# Plan\n\n- [ ] Koupit hnojivo\n")
    let session = try await makeIndexedSession(folder)
    session.abilities = phone
    return session
}

@MainActor
private func board(_ session: VaultSession, _ text: String) async throws -> ViewPanelModel {
    #expect(session.openNewView(definition: text) == nil)
    let model = try #require(session.openView)
    // The session evaluates the view on its own when it shows it; a second evaluation would overtake it.
    for _ in 0..<200 where model.result == nil { try await Task.sleep(for: .milliseconds(20)) }
    return model
}

@MainActor
private func card(_ model: ViewPanelModel, titled title: String) throws -> KanbanCard {
    guard case .kanban(let board)? = model.result else { throw CocoaError(.featureUnsupported) }
    return try #require(board.lanes.flatMap(\.cards).first { $0.title.hasPrefix(title) })
}

private func text(_ folder: TempFolder, _ path: String) throws -> String {
    try #require(String(bytes: try folder.read(path), encoding: .utf8))
}

@MainActor
@Suite struct ViewPhoneTests {
    @Test func aViewTakesThePlaceOfTheNoteAndBackReturns() async throws {
        let folder = try TempFolder()
        let session = try await phoneSession(folder)
        defer { session.stop() }
        session.open("Zahrada.md")
        _ = try await board(session, "type: kanban\nitems: tasks")
        #expect(session.tabs.count == 1)
        #expect(session.openNotePath == nil)
        #expect(session.canGoBack)
        session.goBack()
        #expect(session.openView == nil)
        #expect(session.openNotePath == "Zahrada.md")
        #expect(!session.hasViewBehindNote)

        session.goForward()
        session.open("Plan.md")
        #expect(session.openView == nil)
        #expect(session.hasViewBehindNote)
        session.goBack()
        #expect(session.openView != nil)
    }

    @Test func aTaskAndANoteMoveByTheMenu() async throws {
        let folder = try TempFolder()
        let session = try await phoneSession(folder)
        defer { session.stop() }
        let tasks = try await board(session, "type: kanban\nitems: tasks")
        await tasks.moveCard(try card(tasks, titled: "Koupit").id, toLane: "done")
        #expect(tasks.actionFailure == nil)
        #expect(try text(folder, "Plan.md").contains("- [x] Koupit hnojivo"))

        let notes = try await board(session, "type: kanban\nitems: notes\nby: status\nlanes: [idea, active]")
        await notes.moveCard(try card(notes, titled: "Zahrada").id, toLane: "active")
        #expect(notes.actionFailure == nil)
        #expect(try text(folder, "Zahrada.md").contains("status: active"))
    }

    @Test func aMoveThatNoLongerFitsTheFileIsRefused() async throws {
        let folder = try TempFolder()
        let session = try await phoneSession(folder)
        defer { session.stop() }
        let tasks = try await board(session, "type: kanban\nitems: tasks")
        let id = try card(tasks, titled: "Koupit").id
        try folder.write("Plan.md", "# Plan\n\nBez úkolů\n")
        await tasks.moveCard(id, toLane: "done")
        let failure = try #require(tasks.actionFailure)
        #expect(!ViewMessages.failure(failure).isEmpty)
        #expect(try text(folder, "Plan.md") == "# Plan\n\nBez úkolů\n")
    }

    @Test func aCalendarIsReadAsACalendar() async throws {
        let folder = try TempFolder()
        let session = try await phoneSession(folder)
        defer { session.stop() }
        let model = try await board(session, "type: calendar")
        guard case .calendar? = model.result else {
            Issue.record("the screen tells a calendar by its result")
            return
        }
    }

    @Test func aSavedViewDeletedWhileShownStaysAsNotSaved() async throws {
        let folder = try TempFolder()
        let session = try await phoneSession(folder)
        defer { session.stop() }
        try SavedViewStore(vault: session.vault).save(
            SavedView(name: "Board", definitionText: "type: kanban\nitems: tasks"))
        session.openSavedView("Board")
        let model = try #require(session.openView)
        try SavedViewStore(vault: session.vault).delete(name: "Board")
        session.reconcileOpenSavedViews()
        #expect(session.openView === model)
        #expect(model.isNotSaved && model.hasBeenSaved)
        // What a phone tab remembers follows: the same view is now a draft.
        let target = try #require(session.shownViewTarget)
        #expect(target != .saved("Board"))
        session.open("Plan.md")
        #expect(session.showAgain(target) && session.openView === model)
    }

    @Test func aPhoneTabComesBackToItsView() async throws {
        let folder = try TempFolder()
        let session = try await phoneSession(folder)
        defer { session.stop() }
        _ = try await board(session, "type: kanban\nitems: tasks")
        var memory = NoteTabMemory<String>()
        let view = try #require(session.shownViewTarget)
        memory.record(view: view, for: "notes")
        session.open("Plan.md")
        #expect(memory.restoration(whenChoosing: "notes", current: "Plan.md") { _ in true } == .view(view))
        #expect(session.showAgain(view))
        #expect(session.openView != nil)
        // A note opened from the view takes its place.
        memory.noteChanged(to: "Plan.md", in: "notes")
        #expect(memory.restoration(whenChoosing: "notes", current: "Plan.md") { _ in true } == .nothing)
    }

    /// The notes of a tag have a search of their own (#1725); the phone asks it and never the one of Search.
    @Test func theNotesOfATagDoNotTouchTheQueryOfSearch() async throws {
        let folder = try TempFolder()
        try folder.write("Garden plan.md", "# Garden plan\n\nCompost for the beds #garden\n")
        let session = try await phoneSession(folder)
        defer { session.stop() }
        let search = VaultSearchModel(session: session, debounce: .zero)
        search.query = "hnojivo"
        await search.settle()
        let ofTag = VaultSearchModel(session: session, debounce: .zero)
        ofTag.query = TagSearch.query(for: "garden")
        await ofTag.settle()
        #expect(ofTag.results.map(\.path) == ["Garden plan.md"])
        #expect(search.query == "hnojivo" && search.results.map(\.path) == ["Plan.md"])

        let app = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-iOS")
        for file in ["PhoneTabs", "NotesLists", "NotesSplitView", "NotesTree"] {
            let text = try String(contentsOf: app.appendingPathComponent("\(file).swift"), encoding: .utf8)
            #expect(!text.contains("TagSearch.query"), "\(file).swift")
        }
    }

    @Test func theBoardOfTheTasksTabIsNotOpenedInTheSession() async throws {
        let folder = try TempFolder()
        let session = try await phoneSession(folder)
        defer { session.stop() }
        let model = try #require(session.detachedViewModel(.taskBoard))
        await session.reload(detached: model)
        #expect(try card(model, titled: "Koupit").line != nil)
        #expect(session.openView == nil && session.tabs.isEmpty)
    }
}
