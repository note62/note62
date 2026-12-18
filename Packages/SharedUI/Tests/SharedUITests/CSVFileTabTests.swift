import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A CSV file is an attachment for the vault that opens in the editor as plain text and is drawn as a table
/// (docs/22, docs/05).
@MainActor
@Suite struct CSVFileTabTests {
    private let csv = "Name;Price\nScrew;1,5\n"

    @Test func aCSVFileIsAnAttachmentThatOpensInTheEditor() {
        let file = TreeItem(id: "data/sales.csv", name: "sales.csv", kind: .attachment)
        #expect(file.isCSV)
        #expect(!file.isDiagram)
        #expect(file.opensInEditor)
        #expect(file.isAttachment)
        #expect(file.displayName == "sales.csv")
        #expect(VaultSession.canBeFavorite(file))
        #expect(!TreeItem(id: "a.png", name: "a.png", kind: .attachment).isCSV)
        // a note whose name ends with .csv is still a note
        #expect(!TreeItem(id: "x.csv", name: "x.csv", kind: .note).isCSV)
    }

    @Test func theNameOfACSVFileKeepsItsExtension() {
        #expect(LockedNoteName.stem("data/sales.csv") == "data/sales.csv")
    }

    @Test func theTextIsSavedAsItIsAndDrawnAsATable() throws {
        let folder = try TempFolder()
        try folder.write("sales.csv", csv)
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(vault: vault, path: "sales.csv", text: csv, autosaveDelay: .milliseconds(40))
        #expect(note.isCSV)
        #expect(note.isPlainText)
        #expect(note.diagram == nil)
        #expect(note.previewSource == "| Name | Price |\n| --- | --- |\n| Screw | 1\\,5 |\n")
        #expect(note.text == csv)
    }

    @Test func aChangeOfTheFileMovesTheDiagramRevision() {
        #expect(VaultSession.mayTouchDiagram(.changed("Docs/sales.csv")))
        #expect(VaultSession.mayTouchDiagram(.changed("Docs/SALES.CSV")))
    }

    @Test func aCSVFileInTheEditorIsPlainTextAndAnOrdinaryNoteIsNot() async throws {
        let folder = try TempFolder()
        try folder.write("sales.csv", csv)
        try folder.write("a.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("sales.csv")
        #expect(await eventually { session.openNote?.path == "sales.csv" })
        #expect(session.openNote?.isPlainText == true)
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        #expect(session.openNote?.isPlainText == false)
    }
}
