import Foundation
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

@MainActor
private func savingSession() async throws -> (VaultSession, TempFolder) {
    let folder = try TempFolder()
    try folder.write("A.md", "# A\n")
    let session = try await makeIndexedSession(folder)
    return (session, folder)
}

private func viewFile(_ folder: TempFolder, _ name: String) -> URL {
    folder.url.appendingPathComponent(".note62/views/\(name).json")
}

@MainActor
@Suite struct ViewSavingTests {
    @Test func theTemplatesOfNewViewsAreWrittenTheWayTheEditorWritesThem() async throws {
        for kind in NewViewKind.allCases {
            guard case .success(let definition) = ViewDefinition.parse(block: kind.template) else {
                Issue.record("template of \(kind) is not valid")
                continue
            }
            #expect(ViewQueryForm.analyze(kind.template) == .visual(definition))
        }
    }

    @Test func theTextIsSavedAsItIsWrittenAndReadBackTheSame() async throws {
        let (session, folder) = try await savingSession()
        let text = "# my projects\ntype: table\nlimit: 5\nsource: folder:P"
        #expect(session.openNewView(definition: text) == nil)
        let model = try #require(session.openView)
        try session.saveOpenView(as: "Mine")
        let saved = try SavedViewStore(vault: session.vault).load(name: "Mine")
        #expect(saved.definition == text && saved.formatVersion == 1)
        #expect(FileManager.default.fileExists(atPath: viewFile(folder, "Mine").path))
        // The same view opens from the file with its comments.
        session.closeView()
        session.openSavedView("Mine")
        #expect(session.openView?.sourceText == text)
        #expect(session.openView?.definition == model.definition)
    }

    @Test func aFileWrittenBeforeStillReads() async throws {
        let (session, folder) = try await savingSession()
        let json = """
            {\n  "definition" : "type: table\\nsource: folder:P",\n  "formatVersion" : 1,\n  "name" : "Old"\n}\n
            """
        try FileManager.default.createDirectory(
            at: viewFile(folder, "Old").deletingLastPathComponent(), withIntermediateDirectories: true)
        try json.write(to: viewFile(folder, "Old"), atomically: true, encoding: .utf8)
        session.openSavedView("Old")
        #expect(session.openView?.name == "Old" && session.openView?.definition.source.folder == "P")
        #expect(session.openView?.hasUnsavedChanges == false && session.openView?.hasEdits == false)
    }

    @Test func aTextThatIsNotAValidDefinitionIsNotSaved() async throws {
        let (session, folder) = try await savingSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        let model = try #require(session.openView)
        model.sourceText = "type: table\nlimit:"
        #expect(!model.canSave)
        #expect(throws: ViewSaveError.self) { try session.saveOpenView(as: "Bad") }
        #expect(!FileManager.default.fileExists(atPath: viewFile(folder, "Bad").path))
        model.sourceText = "type: table"
        #expect(throws: SavedViewError.self) { try session.saveOpenView(as: "a/b") }
    }

    @Test func theStateOfUnsavedChangesFollowsEditsAndSaving() async throws {
        let (session, folder) = try await savingSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        let model = try #require(session.openView)
        // A view nobody touched is not "changed", but it was not saved either.
        #expect(!model.hasEdits && model.hasUnsavedChanges)
        let editor = ViewQueryEditorModel(panel: model, sleep: { _ in })
        await editor.edit { $0.limit = 2 }
        #expect(model.hasEdits)
        try session.saveOpenView(as: "V")
        #expect(!model.hasEdits && !model.hasUnsavedChanges)
        await editor.edit { $0.limit = 3 }
        #expect(model.hasEdits && model.hasUnsavedChanges)
        // Back to what is saved: nothing is unsaved.
        await editor.edit { $0.limit = 2 }
        #expect(!model.hasEdits && !model.hasUnsavedChanges)
    }

    @Test func savingAViewOfATabKeepsItsModelForTheTab() async throws {
        let (session, folder) = try await savingSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        let model = try #require(session.openView)
        let tab = try #require(session.activeTabID)
        try session.saveOpenView(as: "V")
        session.open("A.md", inNewTab: true)
        let editor = ViewQueryEditorModel(panel: model, sleep: { _ in })
        await editor.edit { $0.limit = 9 }
        session.activateTab(tab)
        #expect(session.openView === model && session.openView?.definition.limit == 9)
    }

    @Test func renamingMovesTheFileAndFollowsTheOpenTabs() async throws {
        let (session, folder) = try await savingSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        let model = try #require(session.openView)
        try session.saveOpenView(as: "Old")
        let editor = ViewQueryEditorModel(panel: model, sleep: { _ in })
        await editor.edit { $0.limit = 4 }
        let text = model.sourceText
        try session.renameSavedView("Old", to: "Nový název")
        #expect(!FileManager.default.fileExists(atPath: viewFile(folder, "Old").path))
        #expect(FileManager.default.fileExists(atPath: viewFile(folder, "Nový název").path))
        // The saved text is the one that was saved, not the edit that was not.
        let saved = try SavedViewStore(vault: session.vault).load(name: "Nový název")
        #expect(saved.name == "Nový název" && saved.definition != text)
        #expect(model.name == "Nový název" && model.sourceText == text && model.hasUnsavedChanges)
        #expect(session.activeTab?.view == .saved("Nový název"))
        // Another tab and back: the tab finds its view by the new name, with the edit.
        let tab = try #require(session.activeTabID)
        session.open("A.md", inNewTab: true)
        session.activateTab(tab)
        #expect(session.openView === model)
    }

    @Test func renamingToAnExistingNameOrAnInvalidOneChangesNothing() async throws {
        let (session, folder) = try await savingSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "One")
        session.openNewView(.calendar)
        try session.saveOpenView(as: "Two")
        #expect(throws: ViewSaveError.exists("Two")) { try session.renameSavedView("One", to: "Two") }
        #expect(throws: SavedViewError.self) { try session.renameSavedView("One", to: ".hidden") }
        #expect(throws: SavedViewError.self) { try session.renameSavedView("One", to: "  ") }
        #expect(throws: SavedViewError.self) { try session.renameSavedView("Missing", to: "X") }
        #expect(FileManager.default.fileExists(atPath: viewFile(folder, "One").path))
        let two = try String(contentsOf: viewFile(folder, "Two"), encoding: .utf8)
        #expect(two.contains("calendar"))
    }

    @Test func aViewCanBeRenamedToTheSameNameInAnotherCase() async throws {
        let (session, folder) = try await savingSession()
        defer { withExtendedLifetime(folder) {} }
        session.openNewView(.table)
        try session.saveOpenView(as: "projects")
        try session.renameSavedView("projects", to: "Projects")
        let names = try FileManager.default.contentsOfDirectory(
            atPath: viewFile(folder, "x").deletingLastPathComponent().path)
        #expect(names == ["Projects.json"])
    }

    @Test func aViewOfANewerFormatIsNotRenamed() async throws {
        let (session, folder) = try await savingSession()
        let url = viewFile(folder, "Future")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{\"definition\":\"type: table\",\"formatVersion\":99,\"name\":\"Future\"}\n".write(
            to: url, atomically: true, encoding: .utf8)
        #expect(throws: SavedViewError.self) { try session.renameSavedView("Future", to: "Other") }
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
