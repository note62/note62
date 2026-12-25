import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct TemplateMakingTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Work/Meeting.md", "---\nid: 0b5e9a52-0000-4000-8000-000000000001\n---\n# {{title}}\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        try folder.write("Table.csv", "a,b\n")
        return folder
    }

    @Test func theFolderPickedInItsMenuWinsOverTheFolderOfTheTemplate() async throws {
        let folder = try vaultFolder()
        try folder.write("Templates/Project.md", "---\nfolder: Projects\n---\n# {{title}}\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let picked = session.newItemModel(fromTemplate: "Templates/Project.md", inPickedFolder: "Work")
        picked.name = "Plan"
        #expect(await picked.create() == "Work/Plan.md")
        let elsewhere = session.newItemModel(.template("Templates/Project.md"), in: "Work")
        elsewhere.name = "Idea"
        #expect(await elsewhere.create() == "Projects/Idea.md")
    }

    @Test func aNewTemplateMakesTheFolderOfTemplates() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.templates.isEmpty)
        let model = session.newTemplateModel()
        model.name = "Daily"
        #expect(await model.create() == "Templates/Daily.md")
        #expect(session.templates.map(\.name) == ["Daily"])
    }

    @Test func aNoteIsSavedAsATemplateUnderItsNameWithAnIdOfItsOwn() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try #require(session.saveAsTemplateModel(for: "Work/Meeting.md"))
        #expect(model.name == "Meeting")
        #expect(await model.create() == "Templates/Meeting.md")
        let text = try session.vault.readNote(at: "Templates/Meeting.md")
        #expect(text.contains("# {{title}}"))
        #expect(!text.contains("0b5e9a52-0000-4000-8000-000000000001"))
        #expect(folder.exists("Work/Meeting.md"))
    }

    @Test func whatIsTypedInTheOpenNoteIsInTheTemplateAlsoWhileASaveIsUnderWay() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("Work/Meeting.md")
        #expect(await eventually { session.openNote?.path == "Work/Meeting.md" })
        let note = try #require(session.openNote)
        note.editor.applyTextChange(to: note.editor.text + "first\n")
        note.saveNow()
        note.editor.applyTextChange(to: note.editor.text + "second\n")
        #expect(await session.saveAsTemplate("Work/Meeting.md", named: "Copy") == "Templates/Copy.md")
        #expect(try session.vault.readNote(at: "Templates/Copy.md").contains("first\nsecond\n"))
    }

    @Test func aTakenNameIsRefused() async throws {
        let folder = try vaultFolder()
        try folder.write("Templates/Meeting.md", "kept\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try #require(session.saveAsTemplateModel(for: "Work/Meeting.md"))
        #expect(model.error == .exists)
        #expect(await model.create() == nil)
    }

    @Test func lockedNotesFilesFoldersAndTemplatesAreNotSavedAsTemplates() async throws {
        let folder = try vaultFolder()
        try folder.write("Templates/Old.md", "old\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        for path in ["Secret.md.n62lock", "Table.csv", "Work", "Templates/Old.md", "Nope.md"] {
            #expect(!session.canSaveAsTemplate(path), "\(path)")
            #expect(session.saveAsTemplateModel(for: path) == nil, "\(path)")
        }
    }
}
