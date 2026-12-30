import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor private final class FakeWriter: WebClipWriter {
    var written: [ShareClip] = []
    var failing = false

    func captureWebClip(
        _ clip: ShareClip, attachments: [AttachmentSource], id: String, pictures: ArticlePictures
    ) async throws -> String {
        if failing { throw QuickCaptureError.failed(message: "disk") }
        written.append(clip)
        return "WebClips/\(written.count).md"
    }
}

private final class Switch: @unchecked Sendable {
    var on: Bool
    init(_ on: Bool) { self.on = on }
}

@MainActor @Suite struct ShareClipIntakeTests {
    private let clip = ShareClip(
        url: "https://example.com/a", title: "A", captured: Date(timeIntervalSince1970: 1_797_586_200))

    private func mailbox() -> ShareClipMailbox {
        ShareClipMailbox(
            directory: FileManager.default.temporaryDirectory.appending(path: "n62-intake-" + UUID().uuidString))
    }

    @Test func writtenRecordIsDeleted() async throws {
        let box = mailbox()
        _ = try box.submit(clip)
        let writer = FakeWriter()
        let result = await ShareClipIntake(mailbox: box, writer: { writer }).drain()
        #expect(result == .init(written: ["WebClips/1.md"], rejected: 0, kept: 0))
        #expect(writer.written == [clip])
        #expect(box.pending().isEmpty)
    }

    @Test func brokenRecordIsSetAsideAndTheRestGoesOn() async throws {
        let box = mailbox()
        try FileManager.default.createDirectory(at: box.directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: box.directory.appending(path: "a.json"))
        _ = try box.submit(clip)
        let writer = FakeWriter()
        let result = await ShareClipIntake(mailbox: box, writer: { writer }).drain()
        #expect(result.written.count == 1)
        #expect(result.rejected == 1)
        #expect(box.pending().isEmpty)
        let rejected = box.directory.appending(path: "rejected")
        #expect(FileManager.default.fileExists(atPath: rejected.appending(path: "a.json").path))
        #expect(FileManager.default.fileExists(atPath: rejected.appending(path: "a.json.error.txt").path))
    }

    @Test func recordThatIsNoWebLinkIsSetAside() async throws {
        let box = mailbox()
        _ = try box.submit(ShareClip(url: "file:///etc/hosts", captured: .now))
        let writer = FakeWriter()
        let result = await ShareClipIntake(mailbox: box, writer: { writer }).drain()
        #expect(result == .init(written: [], rejected: 1, kept: 0))
        #expect(writer.written.isEmpty)
    }

    @Test func recordThatCannotBeReadNowWaits() async throws {
        let box = mailbox()
        // Reading a folder fails like reading a protected file on a locked device: not a decoding error.
        try FileManager.default.createDirectory(
            at: box.directory.appending(path: "a.json"), withIntermediateDirectories: true)
        let writer = FakeWriter()
        let result = await ShareClipIntake(mailbox: box, writer: { writer }).drain()
        #expect(result == .init(written: [], rejected: 0, kept: 1))
        #expect(box.pending().count == 1)
    }

    @Test func recordWhoseFileIsMissingIsSetAside() async throws {
        let box = mailbox()
        _ = try box.submit(ShareClip(files: [ShareClipFile(path: "0/a.pdf")], captured: .now))
        let writer = FakeWriter()
        let result = await ShareClipIntake(mailbox: box, writer: { writer }).drain()
        #expect(result == .init(written: [], rejected: 1, kept: 0))
        #expect(writer.written.isEmpty)
    }

    @Test func failedWriteKeepsTheRecordForTheNextRun() async throws {
        let box = mailbox()
        _ = try box.submit(clip)
        let writer = FakeWriter()
        writer.failing = true
        let intake = ShareClipIntake(mailbox: box, writer: { writer })
        #expect(await intake.drain() == .init(written: [], rejected: 0, kept: 1))
        #expect(box.pending().count == 1)
        writer.failing = false
        #expect(await intake.drain().written.count == 1)
        #expect(box.pending().isEmpty)
    }

    @Test func failedDeletionDoesNotMakeTheNoteTwice() async throws {
        let box = mailbox()
        _ = try box.submit(clip)
        let writer = FakeWriter()
        struct Stuck: Error {}
        let failing = Switch(true)
        let intake = ShareClipIntake(
            mailbox: box, writer: { writer },
            remove: { entry in
                if failing.on { throw Stuck() }
                try box.remove(entry)
            })
        #expect(await intake.drain() == .init(written: ["WebClips/1.md"], rejected: 0, kept: 1))
        #expect(box.pending().count == 1)
        failing.on = false
        let second = await intake.drain()
        #expect(second.written.isEmpty)
        #expect(second.kept == 0)
        #expect(writer.written.count == 1)
        #expect(box.pending().isEmpty)
    }

    @Test func withoutAVaultTheRecordsWait() async throws {
        let box = mailbox()
        _ = try box.submit(clip)
        let result = await ShareClipIntake(mailbox: box, writer: { nil }).drain()
        #expect(result == .init(written: [], rejected: 0, kept: 1))
        #expect(box.pending().count == 1)
    }

    @Test func startTakesWhatIsThereAndWhatComesLater() async throws {
        let box = mailbox()
        _ = try box.submit(clip)
        let writer = FakeWriter()
        let intake = ShareClipIntake(mailbox: box, writer: { writer })
        intake.start()
        defer { intake.stop() }
        for _ in 0..<100 where writer.written.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(writer.written.count == 1)
        _ = try box.submit(clip)
        for _ in 0..<100 where writer.written.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(writer.written.count == 2)
    }
}

@MainActor @Suite struct WebClipSessionTests {
    private let clip = ShareClip(
        url: "https://example.com/a", title: "Fancy page", tags: ["web"], selection: "quoted",
        captured: Date(timeIntervalSince1970: 1_797_586_200))

    @Test func noteGoesToWebClipsInTheFolderWithTheRoleAndNothingIsOverwritten() async throws {
        let folder = try TempFolder()
        try folder.write("Zdroje/a.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.resources, to: "Zdroje")
        let first = try await session.captureWebClip(clip, id: "id1")
        let second = try await session.captureWebClip(clip, id: "id2")
        #expect(first == "Zdroje/WebClips/Fancy page.md")
        #expect(second == "Zdroje/WebClips/Fancy page 2.md")
        let text = try String(contentsOf: folder.url.appendingPathComponent(first), encoding: .utf8)
        #expect(withoutNewID(text).hasPrefix("---\nshare_id: \"id1\"\nsource_url: \"https://example.com/a\"\n"))
        #expect(text.hasSuffix("[Fancy page](https://example.com/a)\n\n> quoted\n"))
        #expect(session.openNotePath == nil)
    }

    @Test func interruptedImportIsRecognizedByTheNoteItMade() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let first = try await session.captureWebClip(clip, id: "same")
        // The app ended before the record was marked: the next run gets the same record again.
        let again = try await session.captureWebClip(clip, id: "same")
        #expect(again == first)
        #expect(try await session.captureWebClip(clip, id: "other") == "Resources/WebClips/Fancy page 2.md")
        let text = try String(contentsOf: folder.url.appendingPathComponent(first), encoding: .utf8)
        #expect(text.contains("\nshare_id: \"same\"\n"))
    }

    @Test func interruptedImportOfALongAddressIsRecognizedToo() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let long = ShareClip(
            url: "https://example.com/?q=" + String(repeating: "a", count: 3000), title: "Long", captured: clip.captured
        )
        let first = try await session.captureWebClip(long, id: "long")
        #expect(try await session.captureWebClip(long, id: "long") == first)
    }

    @Test func withoutTheRoleItIsResourcesWebClips() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(try await session.captureWebClip(clip, id: "id1") == "Resources/WebClips/Fancy page.md")
    }

    @Test func sharedTextGoesToTheInboxWithTheComment() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let shared = ShareClip(
            tags: ["idea"], text: "# First line\r\nSecond", comment: "Why", captured: clip.captured)
        let path = try await session.captureWebClip(shared, id: "t1")
        #expect(path == "Inbox/First line.md")
        let text = try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
        #expect(text.contains("\nshare_id: \"t1\"\n"))
        #expect(text.contains("tags: [\"idea\"]"))
        #expect(!text.contains("source_url"))
        #expect(text.hasSuffix("---\n\nWhy\n\n# First line\nSecond\n"))
        #expect(try await session.captureWebClip(shared, id: "t1") == path)
    }

    @Test func chosenPlaceIsUsedOnlyInItsVaultWhileItExists() async throws {
        let folder = try TempFolder()
        try folder.write("Work/a.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        var chosen = clip
        chosen.place = .folder("Work")
        chosen.vault = session.vault.id
        #expect(session.shareFolder(for: chosen) == "Work")
        chosen.vault = UUID()
        #expect(session.shareFolder(for: chosen) == "Resources/WebClips")
        chosen.vault = session.vault.id
        chosen.place = .folder("Gone")
        #expect(session.shareFolder(for: chosen) == "Resources/WebClips")
        chosen.place = .inbox
        #expect(session.shareFolder(for: chosen) == "Inbox")
        #expect(
            session.shareFolder(for: ShareClip(text: "t", place: .webClips, captured: .now)) == "Resources/WebClips")
        #expect(session.shareFolder(for: ShareClip(text: "t", captured: .now)) == "Inbox")
    }

    // Until the first scan the tree is empty: a chosen folder would look deleted and the list of places empty.
    @Test func nothingIsTakenOrListedBeforeTheTreeIsRead() async throws {
        let folder = try TempFolder()
        try folder.write("Work/a.md")
        let loaded = try await makeSession(folder)
        defer { loaded.stop() }
        let session = VaultSession(vault: loaded.vault)
        defer { session.stop() }
        var chosen = clip
        chosen.place = .folder("Work")
        chosen.vault = session.vault.id
        let container = folder.url.appendingPathComponent(".container")
        session.writeSharePlaces(to: container)
        #expect(SharePlaces.load(from: container) == nil)
        await #expect(throws: QuickCaptureError.failed(message: "")) {
            try await session.captureWebClip(chosen, id: "early")
        }
        await session.start()
        #expect(try await session.captureWebClip(chosen, id: "early") == "Work/Fancy page.md")
    }

    @Test func lockedFolderGetsNoPlainTextAndIsNotInThePlaces() async throws {
        let folder = try TempFolder()
        try folder.write("Open/a.md")
        try folder.write("Secret/Deeper/b.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try LockedFolderStorage(vaultRoot: session.vault.rootURL).mark("Secret")
        let container = folder.url.appendingPathComponent(".container")
        session.writeSharePlaces(to: container)
        let places = try #require(SharePlaces.load(from: container))
        #expect(places == SharePlaces(vault: session.vault.id, folders: ["Open"]))
        var chosen = ShareClip(text: "private words", captured: .now)
        chosen.place = .folder("Secret")
        chosen.vault = session.vault.id
        // The folder has no public key here: nothing can be encrypted, so nothing is written.
        await #expect(throws: QuickCaptureError.locked) {
            try await session.captureWebClip(chosen, id: "s1")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path + "/Secret") == ["Deeper"])
    }

    @Test func recordWithoutAWebLinkWritesNothing() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.empty) {
            try await session.captureWebClip(ShareClip(url: "nope", captured: .now), id: "x")
        }
    }
}
