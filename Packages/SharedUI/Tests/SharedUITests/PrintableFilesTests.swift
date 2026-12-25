import CoreGraphics
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Printing of a file of the vault (#1098): what can be printed, what goes to the printer, and the rules of a
/// protected file. Nothing is printed here.
@MainActor
@Suite struct PrintableFilesTests {
    private static func pdf(password: String? = nil) -> [UInt8] {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        var options: [CFString: Any] = [:]
        if let password {
            options[kCGPDFContextUserPassword] = password
            options[kCGPDFContextOwnerPassword] = password + "-owner"
        }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, options as CFDictionary)
        else { return [] }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return Array(data as Data)
    }

    private func folder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Note.md", "# Note\n")
        try folder.writeBytes("doc.pdf", Self.pdf())
        try folder.writeBytes("sealed.pdf", Self.pdf(password: "pw"))
        try folder.writeBytes("photo.png", imageBytes())
        try folder.write("art/my drawing (1).svg", "<svg xmlns=\"http://www.w3.org/2000/svg\"/>")
        try folder.write("flow.mmd", "flowchart TD\n    A --> B\n")
        try folder.write("data.zip", "x")
        try folder.write("table.csv", "a,b\n")
        return folder
    }

    private func start(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        return session
    }

    @Test func theKindOfAPrintableFileComesFromItsName() {
        #expect(PrintableFile(path: "a/b.PDF") == .pdf)
        #expect(PrintableFile(path: "p.jpeg") == .image)
        #expect(PrintableFile(path: "p.jpeg.n62lock") == .image)
        #expect(PrintableFile(path: "f.mmd") == .diagram(.mermaid))
        #expect(PrintableFile(path: "f.puml.n62lock") == .diagram(.plantuml))
        #expect(PrintableFile(path: "data.zip") == nil)
        #expect(PrintableFile(path: "table.csv") == nil)
        #expect(PrintableFile(path: "Note.md") == nil)
        #expect(PrintableFile(path: "Note.md.n62lock") == nil)
    }

    @Test func onlyFilesWithSomethingToPrintOfferIt() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        for path in ["doc.pdf", "photo.png", "flow.mmd", "art/my drawing (1).svg"] {
            #expect(session.canPrintFile(path), "\(path)")
            #expect(!session.printNeedsConfirmation(path))
        }
        for path in ["data.zip", "table.csv", "Note.md", "art", "missing.pdf"] {
            #expect(!session.canPrintFile(path), "\(path)")
        }
    }

    @Test func theContentOfEachKind() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        let loaded = await session.printableContent(at: "doc.pdf")
        guard case .content(.pdf(let data)) = loaded else {
            Issue.record("the PDF does not load: \(loaded)")
            return
        }
        #expect(data.starts(with: Data("%PDF".utf8)))
        #expect(await session.printableContent(at: "photo.png") == .content(.image(Data(imageBytes()))))
        #expect(
            await session.printableContent(at: "flow.mmd")
                == .content(
                    .page(
                        markdown: DiagramFile.mermaid.previewMarkdown(for: "flowchart TD\n    A --> B\n"),
                        notePath: "flow.mmd")))
        // An SVG is drawn by the page: iOS has no image type for it.
        #expect(
            await session.printableContent(at: "art/my drawing (1).svg")
                == .content(
                    .page(markdown: "![](<my%20drawing%20%281%29.svg>)\n", notePath: "art/my drawing (1).svg")))
        #expect(await session.printableContent(at: "data.zip") == .failed)
    }

    @Test func aPDFWithAPasswordIsNotPrinted() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        #expect(await session.printableContent(at: "sealed.pdf") == .passwordProtected)
    }

    @Test func aDiagramOpenInTheEditorIsPrintedWithItsUnsavedText() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("flow.mmd")
        #expect(await eventually { session.openNote?.path == "flow.mmd" })
        let note = try #require(session.openNote)
        #expect(note.editor.applyTextChange(to: "flowchart TD\n    %% edited\n"))
        #expect(session.shownPrintablePath == "flow.mmd")
        guard case .content(.page(let markdown, _)) = await session.printableContent(at: "flow.mmd") else {
            Issue.record("the diagram does not load")
            return
        }
        #expect(markdown.contains("%% edited"))
    }

    @Test func aProtectedFileIsPrintedOnlyUnlockedAndAfterAQuestion() async throws {
        let folder = try folder()
        try folder.write("Secret.md", "# Secret\n\n![[photo.png]]\n")
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        let path = "photo.png.n62lock"
        #expect(session.printNeedsConfirmation(path))
        #expect(!session.canPrintFile(path))
        #expect(await session.printableContent(at: path) == .locked)

        try await session.locks.unlock(password: "pw")
        #expect(session.canPrintFile(path))
        #expect(await session.printableContent(at: path) == .content(.image(Data(imageBytes()))))
    }
}
