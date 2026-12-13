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
        #expect(LockedNoteName.stem("Docs/seq.MERMAID") == "seq.MERMAID")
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
        #expect(session.openNote?.previewSource == "# A\n")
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
