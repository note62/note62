import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VaultKit

@testable import SharedUI

private let moment: Date = {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = 12
    parts.day = 13
    parts.hour = 9
    parts.minute = 5
    return Calendar.gregorianLocal.date(from: parts) ?? Date()
}()

/// A PNG of a plain rectangle, made in memory.
private func png(width: Int, height: Int) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let output = NSMutableData()
    guard let image = context?.makeImage(),
        let target = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { return Data() }
    CGImageDestinationAddImage(target, image, nil)
    CGImageDestinationFinalize(target)
    return output as Data
}

private func pageCount(of pdf: Data) -> Int {
    guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider) else { return 0 }
    return document.numberOfPages
}

@Suite struct QuickCaptureRulesTests {
    @Test func titleIsTheFirstUsableLineWithoutMarkdownMarks() {
        #expect(QuickCapture.title(from: "\n## Call the dentist\nmore", fallback: "F") == "Call the dentist")
        #expect(QuickCapture.title(from: "- [ ] Buy milk", fallback: "F") == "Buy milk")
        #expect(QuickCapture.title(from: "a/b: [c]", fallback: "F") == "ab c")
    }

    @Test func titleFallsBackAndIsShortened() {
        #expect(QuickCapture.title(from: " \n #  \n", fallback: "Quick note") == "Quick note")
        let long = String(repeating: "x", count: 200)
        #expect(QuickCapture.title(from: long, fallback: "F").count == QuickCapture.titleLimit)
    }

    @Test func taskLineIsOneOpenTask() {
        #expect(QuickCapture.taskLine(from: "  Pay rent\n tomorrow ") == "- [ ] Pay rent tomorrow")
        #expect(QuickCapture.taskLine(from: " \n ") == nil)
    }

    @Test func appendingKeepsTheNoteAndAddsALine() {
        #expect(QuickCapture.appending("- [ ] a", to: "") == "- [ ] a\n")
        #expect(QuickCapture.appending("- [ ] b", to: "- [ ] a\n") == "- [ ] a\n- [ ] b\n")
        #expect(QuickCapture.appending("- [ ] b", to: "# T\n- [ ] a") == "# T\n- [ ] a\n- [ ] b\n")
    }

    @Test func scanPDFHasAPagePerImageAndSkipsWhatIsNoImage() {
        let pages = [png(width: 40, height: 60), Data([1, 2, 3]), png(width: 80, height: 40)]
        let pdf = ScanPDF.make(from: pages)
        #expect(pdf?.prefix(4) == Data("%PDF".utf8))
        #expect(pdf.map(pageCount) == 2)
        #expect(ScanPDF.make(from: [Data([1])]) == nil)
        #expect(ScanPDF.make(from: []) == nil)
    }
}

@MainActor @Suite struct QuickCaptureSessionTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeSession(folder)
        session.now = { moment }
        return session
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func inboxTextBecomesANoteInTheFolderWithTheRoleAndIsNotOpened() async throws {
        let folder = try TempFolder()
        try folder.write("Prijate/a.md")
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.inbox, to: "Prijate")
        let note = try await session.captureToInbox("Call the dentist\nthursday", fallbackTitle: "Quick note")
        #expect(note.path == "Prijate/Call the dentist.md")
        #expect(try withoutNewID(text(folder, note.path)) == "Call the dentist\nthursday\n")
        #expect(session.root.item(at: note.path)?.kind == .note)
        #expect(session.openNotePath == nil)
    }

    @Test func inboxWithoutARoleIsAFolderCalledInboxMadeOnDemand() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let first = try await session.captureToInbox("Idea", fallbackTitle: "Quick note")
        let second = try await session.captureToInbox("Idea", fallbackTitle: "Quick note")
        #expect(first.path == "Inbox/Idea.md")
        #expect(second.path == "Inbox/Idea 2.md")
    }

    @Test func emptyTextWritesNothing() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.empty) {
            try await session.captureToInbox(" \n", fallbackTitle: "Quick note")
        }
        await #expect(throws: QuickCaptureError.empty) { try await session.captureTask("  ") }
        #expect(!folder.exists("Inbox"))
    }

    @Test func taskCreatesTasksNoteThenAppendsToIt() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let path = try await session.captureTask("Pay rent")
        #expect(path == "Inbox/Tasks.md")
        #expect(try withoutNewID(text(folder, path)) == "- [ ] Pay rent\n")
        try await session.captureTask("Call mum @2026-12-20")
        #expect(try withoutNewID(text(folder, path)) == "- [ ] Pay rent\n- [ ] Call mum @2026-12-20\n")
    }

    @Test func taskKeepsWhatTheNoteHasAndGoesToTheRoleFolder() async throws {
        let folder = try TempFolder()
        try folder.write("Prijate/Tasks.md", "# Tasks\n- [x] Old\n")
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.inbox, to: "Prijate")
        try await session.captureTask("New")
        #expect(try text(folder, "Prijate/Tasks.md") == "# Tasks\n- [x] Old\n- [ ] New\n")
    }

    @Test func taskGoesThroughTheEditorWhenTheNoteIsOpen() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Tasks.md", "- [ ] First\n")
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Inbox/Tasks.md")
        #expect(await eventually { session.openNote?.path == "Inbox/Tasks.md" })
        try await session.captureTask("Second")
        #expect(session.openNote?.editor.text == withID("- [ ] First\n- [ ] Second\n", path: "Inbox/Tasks.md"))
    }

    @Test func photoIsStoredNextToTheNoteWhichLinksIt() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let bytes = Data([0xFF, 0xD8, 1, 2, 3])
        let note = try await session.capturePhoto(bytes, fileExtension: "JPG", title: "Photo 2026-12-13")
        #expect(note.path == "Inbox/Photo 2026-12-13.md")
        #expect(note.attachments == ["Inbox/attachments/Photo 2026-12-13-2026-12-13-0905.jpg"])
        #expect(try Data(contentsOf: folder.url.appendingPathComponent(note.attachments[0])) == bytes)
        #expect(try withoutNewID(text(folder, note.path)) == "![[Photo 2026-12-13-2026-12-13-0905.jpg]]\n")
    }

    @Test func photoLinkFollowsTheLinkStyleOfTheVault() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.attachmentLinkStyle = .markdown
        let note = try await session.capturePhoto(Data([1]), fileExtension: "heic", title: "Photo")
        #expect(note.attachments == ["Inbox/attachments/Photo-2026-12-13-0905.heic"])
        #expect(try withoutNewID(text(folder, note.path)) == "![](attachments/Photo-2026-12-13-0905.heic)\n")
    }

    @Test func scanBecomesOnePDFInANewNote() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let pages = [png(width: 30, height: 40), png(width: 30, height: 40), png(width: 30, height: 40)]
        let note = try await session.captureScan(pages: pages, title: "Scan")
        #expect(note.attachments == ["Inbox/attachments/Scan-2026-12-13-0905.pdf"])
        let pdf = try Data(contentsOf: folder.url.appendingPathComponent(note.attachments[0]))
        #expect(pageCount(of: pdf) == 3)
        #expect(try withoutNewID(text(folder, note.path)) == "![[Scan-2026-12-13-0905.pdf]]\n")
    }

    @Test func scanAsImagesGivesOneAttachmentPerPage() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let note = try await session.captureScan(
            pages: [Data([1]), Data([2])], title: "Scan", format: .images, imageExtension: "jpg")
        #expect(
            note.attachments == [
                "Inbox/attachments/Scan-2026-12-13-0905.jpg", "Inbox/attachments/Scan-2026-12-13-0905-2.jpg",
            ])
        #expect(
            try withoutNewID(text(folder, note.path))
                == "![[Scan-2026-12-13-0905.jpg]]\n![[Scan-2026-12-13-0905-2.jpg]]\n")
    }

    @Test func nothingToCaptureLeavesNoNoteBehind() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.empty) {
            try await session.capturePhoto(Data(), fileExtension: "jpg", title: "Photo")
        }
        await #expect(throws: QuickCaptureError.empty) { try await session.captureScan(pages: [], title: "Scan") }
        #expect(throws: Never.self) { _ = ScanPDF.make(from: [Data([9])]) }
        #expect(!folder.exists("Inbox"))
    }
}
