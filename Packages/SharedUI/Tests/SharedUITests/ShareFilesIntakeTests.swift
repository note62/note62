import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor @Suite struct ShareFilesIntakeTests {
    private let vaultFolder: TempFolder
    private let box: ShareClipMailbox

    init() throws {
        vaultFolder = try TempFolder()
        box = ShareClipMailbox(
            directory: FileManager.default.temporaryDirectory.appending(path: "n62-share-" + UUID().uuidString))
    }

    private func file(_ name: String, _ content: String) throws -> URL {
        let directory = box.directory.deletingLastPathComponent().appending(path: "n62-source-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func share(_ files: [URL], photo: Bool = false, clip: ShareClip? = nil) throws {
        var staging = box.staging()
        for url in files { try staging.add(url, photo: photo) }
        _ = try box.submit(clip ?? ShareClip(captured: Date()), staging: staging)
    }

    private func attachments() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: vaultFolder.url.path + "/Inbox/attachments")) ?? [])
            .sorted()
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: vaultFolder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func severalFilesMakeOneNoteAndTheSameNameTwiceStaysTwice() async throws {
        let session = try await makeSession(vaultFolder)
        defer { session.stop() }
        var clip = ShareClip(comment: "Both", captured: Date())
        clip.tags = ["in"]
        try share(
            [try file("Report.pdf", "one"), try file("Report.pdf", "two"), try file("data.unknown", "x")], clip: clip)
        let result = await ShareClipIntake(mailbox: box, writer: { session }).drain()
        #expect(result.written == ["Inbox/Report.md"])
        let names = attachments()
        #expect(names.count == 3)
        let note = try text("Inbox/Report.md")
        #expect(names.allSatisfy { note.contains($0) })
        #expect(note.contains("Both") && note.contains("tags: [\"in\"]"))
        #expect(box.pending().isEmpty)
    }

    @Test func addressWithAContactCardIsAWebClipThatKeepsTheCard() async throws {
        let session = try await makeSession(vaultFolder)
        defer { session.stop() }
        let clip = ShareClip(
            url: "https://example.com/place", title: "Sample Cafe", selection: "Open today", captured: Date())
        try share([try file("Sample.vcf", "BEGIN:VCARD\nTEL:000\nEND:VCARD")], clip: clip)
        let path = session.webClipFolder + "/Sample Cafe.md"
        #expect(await ShareClipIntake(mailbox: box, writer: { session }).drain().written == [path])
        let note = try text(path)
        #expect(note.contains("source_url: \"https://example.com/place\"") && note.contains("type: source"))
        #expect(note.contains("[Sample Cafe](https://example.com/place)") && note.contains("> Open today"))
        let stored = try FileManager.default.contentsOfDirectory(
            atPath: vaultFolder.url.path + "/" + session.webClipFolder + "/attachments")
        #expect(stored.count == 1 && note.contains(stored[0]))
        #expect(box.pending().isEmpty)
    }

    @Test func protectedFolderTakesNoCardAndTheRecordWaits() async throws {
        try vaultFolder.write("Inbox/x.md")
        let session = try await makeSession(vaultFolder)
        defer { session.stop() }
        try LockedFolderStorage(vaultRoot: session.vault.rootURL).mark("Inbox")
        let clip = ShareClip(url: "https://example.com/place", place: .inbox, captured: Date())
        try share([try file("Sample.vcf", "BEGIN:VCARD\nTEL:000\nEND:VCARD")], clip: clip)
        let result = await ShareClipIntake(mailbox: box, writer: { session }).drain()
        #expect(result == .init(written: [], rejected: 0, kept: 1))
        #expect(attachments().isEmpty)
    }

    @Test func photoGoesThroughTheConversionAndIsNamedAfterTheNote() async throws {
        let session = try await makeSession(vaultFolder)
        defer { session.stop() }
        try share([try file("IMG_1.heic", "heic")], photo: true, clip: ShareClip(title: "Trip", captured: Date()))
        let intake = ShareClipIntake(
            mailbox: box, writer: { session }, photo: { _ in .image(Data("jpeg".utf8), fileExtension: "jpg") })
        #expect(await intake.drain().written == ["Inbox/Trip.md"])
        let names = attachments()
        #expect(names.count == 1 && names[0].hasPrefix("Trip-") && names[0].hasSuffix(".jpg"))
    }

    @Test func interruptedTakeoverMakesNoSecondCopy() async throws {
        let session = try await makeSession(vaultFolder)
        defer { session.stop() }
        let first = try file("a.txt", "same")
        let second = try file("a.txt", "same")
        try share([first, second])
        // The app was killed after one of the files was stored, before the note.
        _ = session.storeAttachments([.file(first)], forNote: "Inbox/a.md")
        #expect(attachments().count == 1)
        #expect(await ShareClipIntake(mailbox: box, writer: { session }).drain().written == ["Inbox/a.md"])
        #expect(attachments().count == 2)
    }

    @Test func protectedFolderTakesNoFilesAndTheRecordWaits() async throws {
        try vaultFolder.write("Inbox/x.md")
        let session = try await makeSession(vaultFolder)
        defer { session.stop() }
        try LockedFolderStorage(vaultRoot: session.vault.rootURL).mark("Inbox")
        try share([try file("secret.pdf", "private")])
        let result = await ShareClipIntake(mailbox: box, writer: { session }).drain()
        #expect(result == .init(written: [], rejected: 0, kept: 1))
        #expect(attachments().isEmpty)
        #expect(session.attachmentFailure == nil)
        #expect(box.pending().count == 1)
    }
}
