import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A diagram source (`.mermaid`, `.mmd`, `.puml`, `.plantuml`) is an attachment for the vault and opens in the editor
/// as plain text (docs/03, docs/05).
@MainActor
@Suite struct DiagramFileTests {
    private let plantuml = "@startuml\nAlice -> Bob\n@enduml\n"

    @Test func aDiagramFileIsAnAttachmentThatOpensInTheEditor() {
        let diagram = TreeItem(id: "Docs/flow.puml", name: "flow.puml", kind: .attachment)
        #expect(diagram.isDiagram)
        #expect(diagram.diagramLanguage == .plantuml)
        #expect(diagram.opensInEditor)
        #expect(diagram.isAttachment)
        #expect(diagram.displayName == "flow.puml")
        let note = TreeItem(id: "a.md", name: "a.md", kind: .note)
        #expect(!note.isDiagram)
        #expect(note.opensInEditor)
        let image = TreeItem(id: "a.png", name: "a.png", kind: .attachment)
        #expect(!image.isDiagram)
        #expect(!image.opensInEditor)
        // A note whose name looks like a diagram is still a note.
        #expect(TreeItem(id: "x.mmd", name: "x.mmd", kind: .note).diagramLanguage == nil)
    }

    @Test func theNameOfADiagramKeepsItsExtension() {
        #expect(LockedNoteName.stem("flow.puml") == "flow.puml")
        #expect(LockedNoteName.stem("Docs/seq.MERMAID") == "Docs/seq.MERMAID")
        #expect(LockedNoteName.stem("Note.md") == "Note")
        #expect(LockedNoteName.stem("Note.md.n62lock") == "Note")
    }

    @Test func aDiagramFileIsOfferedByQuickOpenByItsName() {
        let root = TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [
                TreeItem(id: "a.md", name: "a.md", kind: .note),
                TreeItem(id: "flow.puml", name: "flow.puml", kind: .attachment),
                TreeItem(id: "pic.png", name: "pic.png", kind: .attachment),
            ])
        let candidates = VaultSession.candidates(tree: root, indexed: [])
        #expect(Set(candidates.map(\.path)) == ["a.md", "flow.puml"])
        #expect(candidates.first { $0.path == "flow.puml" }?.title == "flow.puml")
    }

    @Test func selectingADiagramFileOpensItAsPlainText() async throws {
        let folder = try TempFolder()
        try folder.write("Docs/flow.puml", plantuml)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.select("Docs/flow.puml")
        #expect(await eventually { session.openNote?.path == "Docs/flow.puml" })
        let note = try #require(session.openNote)
        #expect(note.text == plantuml)
        #expect(session.openDiagram == .plantuml)
        #expect(session.openAttachmentPath == nil)
        #expect(session.activeTab?.path == "Docs/flow.puml")
        // No Markdown help: no links, attachments, tags or templates.
        #expect(note.editor.suggestionProvider == nil)
        #expect(note.editor.linkOpener == nil)
        #expect(note.editor.attachmentProvider == nil)
        #expect(note.editor.tagProvider == nil)
        #expect(note.editor.templateProvider == nil)
    }

    @Test func aNoteKeepsItsHelpAndIsNotADiagram() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        #expect(session.openDiagram == nil)
        #expect(session.openNote?.editor.suggestionProvider != nil)
        #expect(session.openNote?.previewSource == withID("# A\n", path: "a.md"))
    }

    @Test func aDiagramFileIsNotANoteForTheIndex() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A #tag\n")
        try folder.write("flow.puml", "@startuml\n# not a heading #nottag\n@enduml\n")
        try folder.write("graph.mermaid", "graph TD\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let notes = try await #require(session.index).notes()
        #expect(notes.map(\.path) == ["a.md"])
        #expect(session.root.notePaths == ["a.md"])
    }

    @Test func historyGoesBackAndForwardThroughDiagramFiles() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        try folder.write("flow.mmd", "graph TD\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        session.select("flow.mmd")
        #expect(await eventually { session.openNote?.path == "flow.mmd" })
        #expect(session.canGoBack)
        session.goBack()
        #expect(await eventually { session.openNote?.path == "a.md" })
        #expect(session.canGoForward)
        session.goForward()
        #expect(await eventually { session.openNote?.path == "flow.mmd" })
    }

    @Test func theTextOfADiagramIsSavedAsItIsAndDrawnFromItsBlock() async throws {
        let folder = try TempFolder()
        try folder.write("flow.puml", plantuml)
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(vault: vault, path: "flow.puml", text: plantuml, autosaveDelay: .milliseconds(40))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        #expect(note.diagram == .plantuml)
        #expect(note.previewSource == "```plantuml\n\(plantuml)```\n")
        buffer.type("Bob -> Carol\n", in: note)
        #expect(note.text.hasSuffix("Bob -> Carol\n"))
        #expect(note.previewSource.contains("Bob -> Carol"))
        note.flushNow()
        let onDisk = try String(contentsOf: folder.url.appendingPathComponent("flow.puml"), encoding: .utf8)
        #expect(onDisk == plantuml + "Bob -> Carol\n")
    }
}

/// "New Diagram": a file with the skeleton of the language, opened in the editor.
@MainActor
@Suite struct NewDiagramTests {
    @Test(arguments: [(DiagramFile.mermaid, "Untitled.mermaid"), (DiagramFile.plantuml, "Untitled.puml")])
    func createsTheFileWithItsSkeletonAndOpensIt(language: DiagramFile, expected: String) async throws {
        let folder = try TempFolder()
        try folder.write("Docs/a.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let path = await session.createDiagram(language, named: "Untitled", in: "Docs")
        #expect(path == "Docs/" + expected)
        let stored = try String(contentsOf: folder.url.appendingPathComponent("Docs/" + expected), encoding: .utf8)
        #expect(stored == language.skeleton)
        #expect(await eventually { session.openNote?.path == "Docs/" + expected })
        #expect(session.openDiagram == language)
        #expect(session.root.item(at: "Docs/" + expected)?.isDiagram == true)
    }

    @Test func theSkeletonsAreDiagrams() {
        #expect(DiagramFile.mermaid.skeleton.hasPrefix("flowchart TD\n"))
        #expect(DiagramFile.plantuml.skeleton.hasPrefix("@startuml\n"))
        #expect(DiagramFile.plantuml.skeleton.hasSuffix("@enduml\n"))
        #expect(DiagramFile.mermaid.defaultExtension == "mermaid")
        #expect(DiagramFile.plantuml.defaultExtension == "puml")
    }

    @Test func aTakenNameGetsANumberAndNothingIsReplaced() async throws {
        let folder = try TempFolder()
        try folder.write("Untitled.puml", "@startuml\nmine\n@enduml\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let first = await session.createDiagram(.plantuml, named: "Untitled")
        let second = await session.createDiagram(.plantuml, named: "Untitled")
        #expect(first == "Untitled 2.puml")
        #expect(second == "Untitled 3.puml")
        let mine = try String(contentsOf: folder.url.appendingPathComponent("Untitled.puml"), encoding: .utf8)
        #expect(mine == "@startuml\nmine\n@enduml\n")
    }

    @Test func aNameWithForbiddenCharactersIsCleaned() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await session.createDiagram(.mermaid, named: "A/B: tok") == "AB tok.mermaid")
        #expect(await session.createDiagram(.mermaid, named: "///") == nil)
    }
}

/// What the review of the first part found: the place of a diagram file in names, paths and platforms.
@MainActor
@Suite struct DiagramFileReviewTests {
    @Test func quickOpenFindsADiagramByItsFolderAndName() {
        let model = QuickOpenModel(candidates: [
            QuickOpenCandidate(path: "Docs/flow.puml", title: "flow.puml"),
            QuickOpenCandidate(path: "Other/flow.puml", title: "flow.puml"),
            QuickOpenCandidate(path: "Docs/flow.md", title: "flow"),
        ])
        model.query = "Docs/flow"
        #expect(Set(model.results.map(\.path)) == ["Docs/flow.puml", "Docs/flow.md"])
        model.query = "Other/flow"
        #expect(model.results.map(\.path) == ["Other/flow.puml"])
    }

    @Test func quickOpenOffersDiagramsOnlyWhereTheEditorHandlesThem() {
        let root = TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [
                TreeItem(id: "a.md", name: "a.md", kind: .note),
                TreeItem(id: "flow.puml", name: "flow.puml", kind: .attachment),
            ])
        let paths = Set(VaultSession.candidates(tree: root, indexed: []).map(\.path))
        #expect(paths == (TreeItem.editsDiagrams ? ["a.md", "flow.puml"] : ["a.md"]))
        let diagram = root.item(at: "flow.puml")
        #expect(diagram?.opensInEditor == TreeItem.editsDiagrams)
        #if os(macOS)
        #expect(TreeItem.editsDiagrams)
        #endif
    }

    @Test(arguments: [("flow.puml", "flow (local copy).puml"), ("Docs/Seq.MERMAID", "Docs/Seq (local copy).MERMAID")])
    func aConflictKeepsTheTypedTextInACopyOfTheSameKind(path: String, copy: String) async throws {
        let folder = try TempFolder()
        try folder.write(path, "graph TD\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(vault: vault, path: path, text: "graph TD\n", autosaveDelay: .seconds(60))
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("A --> B\n", in: note)
        try folder.write(path, "graph LR\n")
        #expect(note.close())
        let kept = try String(contentsOf: folder.url.appendingPathComponent(copy), encoding: .utf8)
        #expect(kept == "graph TD\nA --> B\n")
        let theirs = try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
        #expect(theirs == "graph LR\n")
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("flow (local copy).md").path))
    }
}
