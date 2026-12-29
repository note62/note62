import Foundation
import Testing
import VaultKit

@testable import PreviewKit
@testable import SharedUI

@Suite struct NoteExportRulesTests {
    @Test func aMarkdownNoteIsOffered() {
        #expect(NoteExportRules.isOffered(path: "Folder/Plan.md", isPlainText: false))
    }

    @Test func aLockedNoteIsNeverOffered() {
        #expect(!NoteExportRules.isOffered(path: "Folder/Plan.md.n62lock", isPlainText: false))
    }

    @Test func aPlainTextFileIsNotOffered() {
        #expect(!NoteExportRules.isOffered(path: "tok.mermaid", isPlainText: true))
    }
}

/// Print and export must not work on a note the person does not see (#1239). No window is opened.
@MainActor
@Suite struct ExportableNoteTests {
    private func session() async throws -> (VaultSession, TempFolder) {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.writeBytes("picture.png", [0x89, 0x50, 0x4E, 0x47])
        let session = try await makeIndexedSession(folder)
        session.open("A.md")
        #expect(await eventually { session.openNote != nil })
        return (session, folder)
    }

    private func finish(_ session: VaultSession, _ folder: TempFolder) {
        session.stop()
        withExtendedLifetime(folder) {}
    }

    @Test func theNoteOnScreenIsOffered() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        #expect(session.exportableNote?.path == "A.md")
    }

    @Test func aNoteBehindAnAttachmentIsNotOffered() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.select("picture.png")
        #expect(session.openAttachmentPath == "picture.png")
        #expect(session.exportableNote == nil)
        session.closeAttachment()
        #expect(session.exportableNote?.path == "A.md")
    }

    @Test func aNoteBehindAListOfTasksIsNotOffered() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.openInTab(.tasks(.today))
        #expect(session.taskView != nil)
        #expect(session.exportableNote == nil)
    }

    @Test func aNoteBehindAViewIsNotOffered() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.openNewView(.table)
        #expect(session.openView != nil)
        #expect(session.exportableNote == nil)
    }
}

@Suite struct NoteExportNameTests {
    @Test func theNameOfTheFileIsTheNameOfTheNote() {
        #expect(NoteExportFormat.pdf.fileName(for: "A/B/Plan.md") == "Plan.pdf")
        #expect(NoteExportFormat.docx.fileName(for: "Plan.v2.md") == "Plan.v2.docx")
    }

    @Test(arguments: [
        ("a/b:c.md", "a-b-c.md"), ("what? *now*.pdf", "what- -now-.pdf"), (".hidden.md", "hidden.md"),
        ("tab\there.html", "tab-here.html"), (".md", "md"), ("", "note"),
    ])
    func charactersThatAreNotAllowedAreReplaced(name: String, safe: String) {
        #expect(TemporaryExports.safeName(name) == safe)
    }

    @Test func aLongNameIsCutAndKeepsItsExtension() {
        let safe = TemporaryExports.safeName(String(repeating: "č", count: 300) + ".docx")
        #expect(safe.utf8.count <= 255)
        #expect(safe.hasSuffix("č.docx"))
    }
}

@MainActor
@Suite struct TemporaryExportsTests {
    private struct Failure: Error {}

    private let exports = TemporaryExports(
        root: FileManager.default.temporaryDirectory.appendingPathComponent("note62-test-\(UUID().uuidString)"))
    private let manager = FileManager.default

    private func folders() -> [String] { (try? manager.contentsOfDirectory(atPath: exports.root.path)) ?? [] }

    private func make(_ name: String, _ text: String) async throws -> URL {
        try await exports.make(named: name) { try Data(text.utf8).write(to: $0) }
    }

    @Test func twoExportsOfTheSameNameDoNotMeet() async throws {
        defer { exports.removeLeftovers() }
        let first = try await make("Plan.md", "one")
        let second = try await make("Plan.md", "two")
        #expect(first != second)
        #expect(first.lastPathComponent == "Plan.md")
        #expect(try String(contentsOf: first, encoding: .utf8) == "one")
        #expect(try String(contentsOf: second, encoding: .utf8) == "two")
    }

    // The share sheet calls the same completion after success and after cancel.
    @Test func theFileAndItsFolderGoWhenTheSheetCloses() async throws {
        defer { exports.removeLeftovers() }
        let file = try await make("Plan.pdf", "x")
        exports.remove(file)
        #expect(!manager.fileExists(atPath: file.path))
        #expect(folders().isEmpty)
    }

    @Test func aFailedExportLeavesNothing() async {
        defer { exports.removeLeftovers() }
        await #expect(throws: Failure.self) {
            _ = try await exports.make(named: "Plan.pdf") { url in
                try Data("half".utf8).write(to: url)
                throw Failure()
            }
        }
        #expect(folders().isEmpty)
    }

    @Test func aFileOutsideTheExportsIsNeverRemoved() throws {
        let other = manager.temporaryDirectory.appendingPathComponent("note62-test-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: other)
        defer { try? manager.removeItem(at: other) }
        exports.remove(other)
        #expect(manager.fileExists(atPath: other.path))
    }

    @Test func leftoversOfAnEarlierRunAreRemoved() async throws {
        let file = try await make("Plan.md", "x")
        exports.removeLeftovers()
        #expect(!manager.fileExists(atPath: file.path))
        #expect(!manager.fileExists(atPath: exports.root.path))
    }

    @Test func theSharedCopyHasTheTextThatWasNotSavedYet() async throws {
        defer { exports.removeLeftovers() }
        let vault = manager.temporaryDirectory.appendingPathComponent("note62-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: vault) }
        try manager.createDirectory(at: vault, withIntermediateDirectories: true)
        try Data("saved\n".utf8).write(to: vault.appendingPathComponent("Plan.md"))
        let session = VaultSession(
            vault: try Vault.open(at: vault), watcherBackend: .polling(interval: 0.1), autosaveDelay: .seconds(600),
            dayNotifications: NotificationCenter())
        await session.start()
        defer { session.stop() }
        session.open("Plan.md")
        #expect(await eventually { session.openNote?.path == "Plan.md" })
        let note = try #require(session.openNote)
        #expect(note.editor.applyTextChange(to: "saved\nnot saved yet\n"))
        #expect(note.isDirty)
        let file = try await exports.make(named: "Plan.md") { try Data(note.text.utf8).write(to: $0) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "saved\nnot saved yet\n")
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct NoteExportPicturesTests {
    /// A picture that is not decoded in time would be missing in the PDF (#1482); the other formats take the file.
    @Test func onlyThePDFIsPreparedForPaper() async throws {
        let folder = try TempFolder()
        for format in [NoteExportFormat.pdf, .html] {
            let exporter = PreviewExporter(
                vaultRoot: folder.url, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
            try await format.write(
                text: "![](photo.jpg)\n", path: "N.md", to: folder.url.appendingPathComponent("file"), using: exporter)
            let decoding =
                try await exporter.controller.callJS("return document.querySelector('#content img').decoding")
                as? String
            #expect((decoding == "sync") == (format == .pdf))
        }
    }
}

@Suite struct PaperSizeTests {
    @Test func lettersWhereLetterIsTheStandardElseA4() {
        #expect(PaperSize.points(forRegion: "US") == CGSize(width: 612, height: 792))
        #expect(PaperSize.points(forRegion: "ca") == CGSize(width: 612, height: 792))
        #expect(PaperSize.points(forRegion: "CZ") == CGSize(width: 595.28, height: 841.89))
        #expect(PaperSize.points(forRegion: nil) == CGSize(width: 595.28, height: 841.89))
    }
}
