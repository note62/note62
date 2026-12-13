import Foundation
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

@MainActor
private func conflictSession() async throws -> (VaultSession, TempFolder) {
    let folder = try TempFolder()
    try folder.write("A.md", "# A\n")
    let session = try await makeIndexedSession(folder)
    return (session, folder)
}

/// Waits until the list of the saved views (and what follows reading it) is what the test has made.
@MainActor
private func waitForList(_ session: VaultSession, _ names: [String]) async {
    let seen = await waitUntil(watching: { _ = session.savedViews }, until: { session.savedViews.map(\.name) == names })
    #expect(seen, "the list of the saved views is \(names)")
}

private func file(_ folder: TempFolder, _ name: String) -> URL {
    folder.url.appendingPathComponent(".note62/views/\(name).json")
}

@MainActor
@Suite struct ViewSavingConflictTests {
    @Test func theAnswerReplaceHoldsOnlyForTheNameItWasGivenFor() {
        var prompt = SaveViewPrompt()
        #expect(!prompt.replacing("One"))
        prompt.nameIsTaken(" One ")
        #expect(prompt.replacing("One") && prompt.replacing("One "))
        // Another name is a new question: the old answer is gone, also when the first name comes back.
        prompt.nameEdited(to: "Two")
        #expect(!prompt.replacing("Two") && !prompt.replacing("One"))
        prompt.nameIsTaken("Two")
        prompt.nameEdited(to: "Two")
        #expect(prompt.replacing("Two"))
        #expect(SaveViewPrompt(confirmed: "A").replacing("A"))
    }

    @Test func aDeletedViewStaysInItsTabsWithItsEditsAndIsNotSaved() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        let model = try #require(session.openView)
        let tab = try #require(session.activeTabID)
        let editor = ViewQueryEditorModel(panel: model, sleep: { _ in })
        await editor.edit { $0.limit = 7 }
        // A second tab shows the same view, so its history has the entry as well.
        session.open("A.md", inNewTab: true)
        try session.deleteSavedView("A")
        // Back to the tab: the view is there with its edits, as a view that is not saved.
        session.activateTab(tab)
        #expect(session.openView === model)
        #expect(model.name == nil && model.hasBeenSaved && model.hasUnsavedChanges)
        #expect(model.definition.limit == 7 && model.isNotSaved)
        if case .draft? = session.activeTab?.view {} else { Issue.record("the tab shows a draft") }
        // Going to another tab and back keeps it.
        session.open("A.md", inNewTab: true)
        session.activateTab(tab)
        #expect(session.openView === model)
    }

    @Test func aViewDeletedInAnotherWindowBecomesADraftWhenTheListIsRead() async throws {
        let (session, folder) = try await conflictSession()
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        let model = try #require(session.openView)
        await waitForList(session, ["A"])
        try FileManager.default.removeItem(at: file(folder, "A"))
        session.refreshSavedViews()
        let draft = await waitUntil(watching: { _ = model.name }, until: { model.name == nil })
        #expect(draft, "the view lost its name")
        #expect(model.name == nil && session.openView === model)
        // Saving it does not bring the file back by itself: it is a view without a name now.
        #expect(!FileManager.default.fileExists(atPath: file(folder, "A").path))
    }

    @Test func aFileChangedOutsideIsNotReplacedWithoutAskingAndIsReadWhenThereAreNoEdits() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        let model = try #require(session.openView)
        let store = SavedViewStore(vault: session.vault)
        await waitForList(session, ["A"])
        // This window has an edit; another one changed the file.
        let editor = ViewQueryEditorModel(panel: model, sleep: { _ in })
        await editor.edit { $0.limit = 5 }
        try store.save(SavedView(name: "A", definitionText: "type: table\nlimit: 1"))
        #expect(throws: ViewSaveError.changedOnDisk("A")) { try session.saveOpenView(as: "A") }
        let kept = try store.load(name: "A").definition
        #expect(kept == "type: table\nlimit: 1")
        // After the answer Replace the edit is saved.
        try session.saveOpenView(as: "A", replacing: true)
        let replaced = try store.load(name: "A").definition
        #expect(replaced.contains("limit: 5"))
        #expect(!model.hasUnsavedChanges)
    }

    @Test func aViewWithoutEditsShowsTheTextAnotherWindowSaved() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        let model = try #require(session.openView)
        await waitForList(session, ["A"])
        try SavedViewStore(vault: session.vault).save(
            SavedView(name: "A", definitionText: "# new\ntype: table\nlimit: 3"))
        session.refreshSavedViews()
        let adopted = await waitUntil(watching: { _ = model.definition }, until: { model.definition.limit == 3 })
        #expect(adopted, "the view took the text of the file")
        #expect(model.definition.limit == 3 && model.sourceText.hasPrefix("# new") && !model.hasUnsavedChanges)
    }

    @Test func savingAViewWhoseFileIsGoneAsksInsteadOfMakingItAgain() async throws {
        let (session, folder) = try await conflictSession()
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        await waitForList(session, ["A"])
        try FileManager.default.removeItem(at: file(folder, "A"))
        #expect(throws: ViewSaveError.missing("A")) { try session.saveOpenView(as: "A") }
        #expect(!FileManager.default.fileExists(atPath: file(folder, "A").path))
        // The answer of the user (Save As with the same name) makes it.
        try session.saveOpenView(as: "A", replacing: true)
        #expect(FileManager.default.fileExists(atPath: file(folder, "A").path))
    }

    @Test func saveAsOverAnotherViewClosesItsTabAndTheQuestionSaysSo() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "One")
        session.openNewView(.calendar)
        // The tab of "One" is another tab than the one of the new view.
        #expect(throws: ViewSaveError.exists("One")) { try session.saveOpenView(as: "One") }
        #expect(session.otherTabShows(savedView: "One"))
        try session.saveOpenView(as: "One", replacing: true)
        #expect(!session.otherTabShows(savedView: "One"))
        #expect(session.tabs.count == 1)
    }

    @Test func aRenameInTheCaseOnlyByAnotherWindowIsFollowedNotRefused() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "projects")
        let model = try #require(session.openView)
        // Another window renamed it: what this window reads under the old name says it is "Projects".
        let url = file(folder, "projects")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["name"] = "Projects"
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        session.reconcileOpenSavedViews()
        #expect(model.name == "Projects")
        #expect(session.activeTab?.view == .saved("Projects"))
    }

    @Test func aFileOfTheViewThatCannotBeReadIsReplacedOnlyWhenTheUserSaysSo() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        try Data("not json".utf8).write(to: file(folder, "A"))
        #expect(throws: ViewSaveError.unreadable("A")) { try session.saveOpenView(as: "A") }
        try session.saveOpenView(as: "A", replacing: true)
        _ = try SavedViewStore(vault: session.vault).load(name: "A")
    }

    @Test func aDeletedViewIsGoneFromTheHistoryOfATabThatNoLongerShowsIt() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        session.open("A.md")
        try session.deleteSavedView("A")
        let history = try #require(session.activeTab?.history)
        #expect(!history.entries.contains { $0.view == .saved("A") })
    }

    @Test func anOpenEditorFollowsTheTextAChangedFileGaveTheView() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        let model = try #require(session.openView)
        // Saving started a read of the list, which compares the file with the text the view holds and could take
        // the text given below for a change of the file; it is finished (and has changed nothing) before the test goes on.
        await waitForList(session, ["A"])
        let editor = ViewQueryEditorModel(panel: model, sleep: { _ in })
        // Another window changed the file; this view has no edits, so it takes the new text.
        await model.adoptFileText("type: table\nlimit: 3")
        #expect(await editor.edit { $0.source.folder = "X" })
        // The edit is made on the new text: the change of the other window is still there, and saving is allowed.
        #expect(editor.editableDefinition?.limit == 3)
        #expect(model.definition.limit == 3 && model.sourceText.contains("limit: 3"))
        #expect(model.definition.source.folder == "X")
    }

    @Test func aDeletedViewOfAnEmptyPanelDoesNotBreakTheNextNote() async throws {
        let (session, folder) = try await conflictSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "A")
        var empty = NavigationHistory()
        empty.removeView(.saved("A"))
        #expect(empty.index == -1 && empty.entries.isEmpty)
        empty.visit("A.md")
        #expect(empty.index == 0 && empty.entries.count == 1)
        // The same through the session: the deleted view with no tab showing it.
        try session.deleteSavedView("A")
        session.open("A.md")
        #expect(session.activeTab?.history.current?.path == "A.md")
    }
}
