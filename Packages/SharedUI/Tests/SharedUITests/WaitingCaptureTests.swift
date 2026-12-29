import Foundation
@_spi(Testing) import LockKit
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// What was taken, shared or checked outside the notes and cannot be written now waits, is said and is stored once
/// (docs/05, docs/10).
@MainActor
@Suite struct WaitingCaptureTests {
    private let titles = QuickCaptureModel.Titles(quickNote: "Quick note", photo: "Photo", scan: "Scan")
    private let photo = Data(imageBytes("synthetic-photo"))
    private let page = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4//8/AwAI/AL+X8nUAQAAAABJRU5ErkJggg==")!

    private func start(protecting name: String? = nil) async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        try folder.write("Inbox/Kept.md", "# Kept\n")
        try folder.write("A.md", "# A\n")
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        if let name { _ = try await session.lockFolder(name) }
        return (folder, session)
    }

    private func drafts(_ support: TempFolder, _ session: VaultSession) -> CaptureDrafts {
        CaptureDrafts(applicationSupport: support.url, vaultID: session.vault.id)
    }

    private func readable(_ url: URL) -> [String] { filesContaining("synthetic-photo", below: url) }

    /// The mark of a folder that is not in the vault: it could be of any folder.
    private func addUnclearMark(_ folder: TempFolder) throws -> URL {
        let marks = folder.url.appending(path: ".note62/locked-folders")
        try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
        let mark = marks.appending(path: "." + JournalStore.identifier(for: "Gone") + ".json.icloud")
        try Data().write(to: mark)
        return mark
    }

    /// iCloud keeps the older kind of placeholder instead of the file.
    private func evict(_ name: String, in folder: TempFolder) throws {
        try FileManager.default.removeItem(at: folder.url.appending(path: name))
        try Data().write(to: folder.url.appending(path: CloudPlaceholder.name(for: name)))
    }

    // MARK: - Photos

    @Test func aPhotoForAProtectedInboxIsStoredEncrypted() async throws {
        let (folder, session) = try await start(protecting: "Inbox")
        defer { session.stop() }
        let model = QuickCaptureModel(session: session, titles: titles)
        await model.savePhoto(photo, fileExtension: "png", isOnlyCopy: true)
        #expect(model.failure == nil)
        #expect(model.saved == "Inbox")
        #expect(folder.exists("Inbox/Photo.md.n62lock"))
        #expect(readable(folder.url).isEmpty)
    }

    @Test func aPhotoWaitsUntilTheProtectedFoldersAreKnown() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let support = try TempFolder()
        let mark = try addUnclearMark(folder)
        let photos = drafts(support, session)
        let model = QuickCaptureModel(session: session, titles: titles, photos: photos)
        await model.savePhoto(photo, fileExtension: "jpg", isOnlyCopy: true)
        #expect(model.failure == .failed(message: VaultSession.captureKeptMessage))
        #expect(readable(folder.url).isEmpty && readable(support.url).isEmpty)
        #expect(filesContaining("N62LOCK", below: support.url).count == 1)
        #expect(await photos.recover(into: session, name: "Photo").isEmpty)

        try FileManager.default.removeItem(at: mark)
        #expect(await photos.recover(into: session, name: "Photo") == ["Inbox/Photo.md.n62lock"])
        #expect(filesContaining("N62LOCK", below: support.url).isEmpty)
        #expect(await photos.recover(into: session, name: "Photo").isEmpty)
    }

    /// The vault cannot be written: a file is where the folder of the attachments would be.
    @Test func aPhotoThatCannotBeWrittenIsKeptAndStoredLater() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let support = try TempFolder()
        try folder.write("Inbox/attachments", "not a folder")
        let photos = drafts(support, session)
        let model = QuickCaptureModel(session: session, titles: titles, photos: photos)
        // One that exists in the library is not kept.
        await model.savePhoto(photo, fileExtension: "jpg")
        #expect(model.failure != nil && readable(support.url).isEmpty)
        await model.savePhoto(photo, fileExtension: "jpg", isOnlyCopy: true)
        #expect(readable(support.url).count == 1)

        try folder.remove("Inbox/attachments")
        #expect(await photos.recover(into: session, name: "Photo") == ["Inbox/Photo.md"])
        #expect(readable(folder.url).count == 1)
        #expect(readable(support.url).isEmpty)
    }

    @Test func aPhotoOfAProtectedNoteIsNeverKeptReadable() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        try await session.lockNote("A.md")
        let support = try TempFolder()
        #expect(drafts(support, session).keep(.image(photo, fileExtension: "jpg"), for: session, note: "A.md"))
        #expect(readable(support.url).isEmpty)
        #expect(
            await drafts(support, session).recover(into: session, name: "Photo") == ["A – Photo.md.n62lock"])
        try folder.remove(".note62/locked.json")
        try folder.remove(".note62/lock-keys")
        #expect(!drafts(support, session).keep(.image(photo, fileExtension: "jpg"), for: session, note: "A.md"))
        #expect(readable(support.url).isEmpty)
    }

    /// Also in the encrypted draft, whose content nobody can change later.
    @Test func aKeptPhotoHasNoLocation() async throws {
        let (folder, session) = try await start(protecting: "Inbox")
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let located = try SyntheticPhoto.data(.jpeg)
        #expect(!SyntheticPhoto.places(in: located).isEmpty)
        #expect(drafts(support, session).keep(.image(located, fileExtension: "jpg"), for: session))
        _ = try await session.locks.unlock(password: "pw")
        let key = try #require(session.locks.currentSession)
        let kept = try FileManager.default.subpathsOfDirectory(atPath: support.url.path)
            .first { $0.hasSuffix(".jpg.n62lock") }
        let sealed = try Data(contentsOf: support.url.appending(path: #require(kept)))
        #expect(SyntheticPhoto.places(in: try key.decrypt(sealed)) == [])
        // One whose location cannot be removed is refused, as everywhere.
        let refused = try SyntheticPhoto.data(.tiff)
        #expect(!drafts(support, session).keep(.image(refused, fileExtension: "tiff"), for: session))
        #expect(session.attachmentFailure?.isPhotoLocation == true)
    }

    // MARK: - A draft is protected like the attachment it becomes

    /// The note is readable, the folder of its attachments is protected.
    private func startWithProtectedAttachments(in parent: String) async throws -> (TempFolder, VaultSession) {
        let (folder, session) = try await start()
        let attachments = VaultPath.join(parent, "attachments")
        try folder.write(attachments + "/Old.txt", "old")
        await session.reload()
        _ = try await session.lockFolder(attachments)
        return (folder, session)
    }

    private func removeKeys(of folder: TempFolder) throws {
        try folder.remove(".note62/locked.json")
        try folder.remove(".note62/lock-keys")
    }

    @Test func aPhotoForProtectedAttachmentsIsNeverKeptReadable() async throws {
        let (folder, session) = try await startWithProtectedAttachments(in: "")
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        #expect(drafts(support, session).keep(.image(photo, fileExtension: "jpg"), for: session, note: "A.md"))
        #expect(readable(support.url).isEmpty)
        #expect(await drafts(support, session).recover(into: session, name: "Photo") == ["A – Photo.md.n62lock"])
        #expect(readable(folder.url).isEmpty)
        try removeKeys(of: folder)
        #expect(!drafts(support, session).keep(.image(photo, fileExtension: "jpg"), for: session, note: "A.md"))
        #expect(readable(support.url).isEmpty)
    }

    /// The Inbox itself is not protected.
    @Test func aScanForProtectedAttachmentsOfTheInboxIsNeverKeptReadable() async throws {
        let (folder, session) = try await startWithProtectedAttachments(in: "Inbox")
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let scans = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let pdf = Data("%PDF synthetic".utf8)
        #expect(session.sealKeptScan(pdf, id: UUID(), in: scans))
        #expect(filesContaining("%PDF", below: support.url).isEmpty)
        #expect(await scans.recover(into: session, name: "Scan") == ["Inbox/Scan.md.n62lock"])
        #expect(filesContaining("%PDF", below: folder.url).isEmpty)
        // A photo of quick capture goes there too.
        #expect(drafts(support, session).keep(.image(photo, fileExtension: "jpg"), for: session))
        #expect(readable(support.url).isEmpty)
        try removeKeys(of: folder)
        #expect(!session.sealKeptScan(pdf, id: UUID(), in: scans))
        #expect(filesContaining("%PDF", below: support.url).isEmpty)
    }

    @Test(arguments: ["note", "folder"])
    func aDrawingForProtectedAttachmentsIsNeverKeptReadable(place: String) async throws {
        let (folder, session) = try await startWithProtectedAttachments(in: place == "note" ? "" : "Inbox")
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let kept = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let photo = photo
        let drawing =
            place == "note"
            ? OpenDrawing(session: session, drafts: kept, target: "A.md") { photo }
            : OpenDrawing(session: session, drafts: kept, newIn: "Inbox") { photo }
        drawing.keep()
        #expect(readable(support.url).isEmpty)
        #expect(filesContaining("N62LOCK", below: support.url).count == 1)
        drawing.finish()
        try removeKeys(of: folder)
        let other = OpenDrawing(session: session, drafts: kept, target: place == "note" ? "A.md" : "Inbox/Kept.md") {
            photo
        }
        other.keep()
        #expect(readable(support.url).isEmpty)
        other.finish()
    }

    @Test func aDrawingIsKeptEncryptedUntilTheProtectedFoldersAreKnown() async throws {
        let (folder, session) = try await start()
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let mark = try addUnclearMark(folder)
        let kept = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let photo = photo
        let drawing = OpenDrawing(session: session, drafts: kept, target: "A.md") { photo }
        drawing.close()
        #expect(readable(support.url).isEmpty)
        #expect(await kept.recover(into: session, name: "Drawing").isEmpty)
        #expect(filesContaining("N62LOCK", below: support.url).count == 1)

        try FileManager.default.removeItem(at: mark)
        #expect(await kept.recover(into: session, name: "Drawing") == ["A – Drawing.md.n62lock"])
        #expect(filesContaining("N62LOCK", below: support.url).isEmpty)
    }

    // MARK: - The app ended between the note and the removal of the draft

    @Test(arguments: [ScanDestination.note("A.md"), .inbox])
    func aScanThatWasStoredIsNotStoredAgain(to destination: ScanDestination) async throws {
        let (folder, session) = try await start()
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let scans = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let model = QuickCaptureModel(session: session, titles: titles, scans: scans)
        await model.takeScan([page])
        let scan = try #require(model.pendingScan)
        _ = try await session.storeScan(scan.pdf, to: destination, title: "Scan") {
            scans.files.markStoring(scan.pdf, id: scan.id, inFolder: $0)
        }
        scans.files.release(scan.id)
        #expect(await scans.recover(into: session, name: "Scan").isEmpty)
        #expect(filesContaining("%PDF", below: support.url).isEmpty)
    }

    /// The file was written and its link was not: nothing shows the scan yet.
    @Test func aScanWithoutItsLinkIsStoredByTheRecovery() async throws {
        let (folder, session) = try await start()
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let scans = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let pdf = Data("%PDF synthetic".utf8)
        let id = UUID()
        #expect(scans.files.keep(pdf, id: id))
        scans.files.markStoring(pdf, id: id, inFolder: "")
        #expect(session.storeAttachments([.image(pdf, fileExtension: "pdf")], forNote: "A.md").count == 1)
        #expect(await scans.recover(into: session, name: "Scan") == ["Inbox/Scan.md"])
    }

    /// Tries that failed left the same file without a link; the one that worked counts. The folder is listed in no
    /// order, so there are several.
    @Test func aScanStoredAtALaterTryIsNotStoredAgain() async throws {
        let (folder, session) = try await start()
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let scans = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let pdf = Data("%PDF synthetic".utf8)
        let id = UUID()
        #expect(scans.files.keep(pdf, id: id))
        scans.files.markStoring(pdf, id: id, inFolder: "")
        for _ in 0..<8 {
            #expect(session.storeAttachments([.image(pdf, fileExtension: "pdf")], forNote: "A.md").count == 1)
        }
        try await session.appendScan(pdf, toNote: "A.md")
        #expect(await scans.recover(into: session, name: "Scan").isEmpty)
        #expect(filesContaining("%PDF", below: support.url).isEmpty)
    }

    /// A scan that waits, its file `My plan.pdf` beside the notes of `Trips 2026`, and the note `text` there. Returns
    /// whether the recovery takes the scan for stored.
    private func isTakenForStored(
        _ text: String, note: String = "Day.md", prepare: (TempFolder) throws -> Void = { _ in }
    ) async throws -> Bool {
        let (folder, session) = try await start()
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let scans = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let pdf = Data("%PDF synthetic".utf8)
        let id = UUID()
        #expect(scans.files.keep(pdf, id: id))
        scans.files.markStoring(pdf, id: id, inFolder: "Trips 2026")
        try folder.write("Trips 2026/attachments/My plan.pdf", "%PDF synthetic")
        try folder.write("Trips 2026/" + note, text)
        try prepare(folder)
        let notes = await scans.recover(into: session, name: "Scan")
        #expect(filesContaining("%PDF", below: support.url).isEmpty)
        #expect(notes == [] || notes == ["Inbox/Scan.md"])
        return notes.isEmpty
    }

    @Test(arguments: [
        "![[My plan.pdf]]", "[[My plan.pdf|the plan]]", "![[Trips 2026/attachments/My plan.pdf]]",
        "[My plan.pdf](attachments/My%20plan.pdf)", "[plan](<attachments/My plan.pdf>)",
        "[plan](./attachments/My%20plan.pdf)", "[plan](../Trips%202026/attachments/My%20plan.pdf)",
    ])
    func aNoteThatLinksTheVeryFileShowsTheScan(link: String) async throws {
        #expect(try await isTakenForStored("# Day\n\n" + link + "\n"))
    }

    @Test(arguments: [
        // Another file whose name ends or starts the same.
        "![[Not My plan.pdf]]", "[plan](attachments/Not%20My%20plan.pdf)", "[[My plan.pdf.txt]]",
        // Another folder.
        "[plan](../Other/attachments/My%20plan.pdf)", "[plan](https://example.org/attachments/My%20plan.pdf)",
        // No link at all.
        "My plan.pdf", "`![[My plan.pdf]]`", "```\n![[My plan.pdf]]\n```", "<!-- ![[My plan.pdf]] -->",
        "[plan]: <attachments/My plan.pdf>",
    ])
    func aNoteThatOnlyNamesTheFileDoesNotShowTheScan(text: String) async throws {
        #expect(try await !isTakenForStored("# Day\n\n" + text + "\n"))
    }

    /// Which file a name means is not certain then.
    @Test(arguments: ["Other/attachments/My plan.pdf", "Trips 2026/more/my plan.pdf"])
    func aScanWithANamesakeIsStoredAgain(namesake: String) async throws {
        let taken = try await isTakenForStored("![[My plan.pdf]]\n") { try $0.write(namesake, "another") }
        #expect(!taken)
    }

    @Test func aNoteThatCannotBeReadDoesNotShowTheScan() async throws {
        let binary = try await isTakenForStored("") { folder in
            try (Data([0xFF, 0xFE, 0x00, 0xD8]) + Data("![[My plan.pdf]]".utf8))
                .write(to: folder.url.appending(path: "Trips 2026/Day.md"))
        }
        #expect(!binary)
        #expect(try await !isTakenForStored("![[My plan.pdf]]\n", note: "Day.txt"))
        let away = try await isTakenForStored("![[My plan.pdf]]\n") { folder in
            let note = folder.url.appending(path: "Trips 2026/Day.md")
            try FileManager.default.removeItem(at: note)
            try Data().write(to: folder.url.appending(path: "Trips 2026/" + CloudPlaceholder.name(for: "Day.md")))
        }
        #expect(!away)
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aScanIsStoredAgainWhenPartOfTheVaultCannotBeRead() async throws {
        var closed: URL?
        defer {
            if let closed {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path)
            }
        }
        let taken = try await isTakenForStored("![[My plan.pdf]]\n") { folder in
            try folder.write("Closed/attachments/My plan.pdf", "another")
            let url = folder.url.appending(path: "Closed")
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            closed = url
        }
        #expect(!taken)
    }

    /// The mark speaks of the content it was made for, not of what was kept under the same name later.
    @Test func aDraftThatChangedAfterItsMarkIsStored() async throws {
        let (folder, session) = try await start()
        defer { withExtendedLifetime(folder) { session.stop() } }
        let support = try TempFolder()
        let scans = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let pdf = Data("%PDF synthetic".utf8)
        let id = UUID()
        #expect(scans.files.keep(pdf, id: id))
        scans.files.markStoring(pdf, id: id, inFolder: "")
        try await session.appendScan(pdf, toNote: "A.md")
        #expect(scans.files.keep(Data("%PDF synthetic, more".utf8), id: id))
        #expect(await scans.recover(into: session, name: "Scan") == ["Inbox/Scan.md"])
        #expect(filesContaining("synthetic, more", below: folder.url).count == 1)
    }

    // MARK: - A file shared to a protected folder

    @Test func aFileSharedToAProtectedFolderIsSaidOnce() async throws {
        let (folder, session) = try await start(protecting: "Inbox")
        defer { withExtendedLifetime(folder) { session.stop() } }
        let group = try TempFolder()
        let mailbox = ShareClipMailbox(directory: group.url.appending(path: "ShareClips"))
        let source = try TempFolder()
        try source.write("report.pdf", "%PDF synthetic")
        var staging = mailbox.staging()
        try staging.add(source.url.appending(path: "report.pdf"))
        try mailbox.submit(ShareClip(title: "", place: .inbox, captured: Date()), staging: staging)
        let intake = ShareClipIntake(mailbox: mailbox, writer: { session })
        #expect(await intake.drain().kept == 1)
        let message = try #require(session.writeRefusal)
        #expect(message.contains("report.pdf") && message.contains("Inbox"))
        session.writeRefusal = nil
        #expect(await intake.drain().kept == 1)
        #expect(session.writeRefusal == nil)
    }

    // MARK: - Notes that are not downloaded

    @Test func aCheckOfANoteThatIsNotDownloadedWaits() async throws {
        let vault = try TempFolder()
        try vault.write("B.md", "- [ ] away @2026-12-11\n")
        let session = try await makeIndexedSession(vault)
        defer { session.stop() }
        try evict("B.md", in: vault)
        let group = try TempFolder()
        let mailbox = TaskCheckMailbox(directory: group.url.appending(path: TaskCheck.folderName))
        try mailbox.submit(
            TaskCheck(
                vaultID: session.vault.id, path: "B.md", note: nil, line: 0, source: "- [ ] away @2026-12-11",
                tapped: Date()))
        let result = await TaskCheckIntake(mailbox: mailbox).drain(into: session)
        #expect(result.refused.isEmpty && result.kept == 1 && result.awaitsDownload)
        #expect(mailbox.pending().count == 1)

        // It is here again.
        try FileManager.default.removeItem(at: vault.url.appending(path: CloudPlaceholder.name(for: "B.md")))
        try vault.write("B.md", "- [ ] away @2026-12-11\n")
        let later = await TaskCheckIntake(mailbox: mailbox).drain(into: session)
        #expect(later.written == 1 && !later.awaitsDownload)
        #expect(mailbox.pending().isEmpty)
    }

    @Test func theTasksOfANoteThatIsNotDownloadedAreOnlyCounted() async throws {
        let vault = try TempFolder()
        let group = try TempFolder()
        try vault.write("A.md", "- [ ] here @2026-12-11\n")
        try vault.write("B.md", "- [ ] synthetic-away @2026-12-11\n")
        let session = try await makeIndexedSession(vault)
        defer { session.stop() }
        let writer = WidgetSnapshotWriter(
            folder: group.url,
            colors: {
                let palette = WidgetSnapshot.Colors(ThemePalette.fallback)
                return (palette, palette)
            }, reload: {})
        await writer.update(session: session)
        #expect(WidgetSnapshot.read(in: group.url)?.items.count == 2)
        try evict("B.md", in: vault)
        await session.bringIndexUpToDate()
        await writer.update(session: session)
        let snapshot = try #require(WidgetSnapshot.read(in: group.url))
        #expect(snapshot.earlier == 2)
        #expect(snapshot.items.map(\.path) == ["A.md"])
        #expect(filesContaining("synthetic-away", below: group.url).isEmpty)
    }

    @Test func unlistingKeepsTheNumbers() {
        let palette = WidgetSnapshot.Colors(ThemePalette.fallback)
        func item(_ id: String, _ day: String, _ path: String) -> WidgetSnapshot.Item {
            WidgetSnapshot.Item(id: id, text: id, day: day, path: path)
        }
        let old = WidgetSnapshot(
            vaultID: UUID(), written: "2026-12-29", through: "2027-01-05",
            items: [
                item("a", "2026-12-28", "A.md"), item("b", "2026-12-28", "B.md"), item("c", "2026-12-30", "B.md"),
            ], earlier: 2, days: ["2026-12-30": 2],
            unlisted: [.init(path: "B.md", days: ["2026-12-30": 1])], light: palette, dark: palette)
        let new = old.unlisting(paths: ["B.md"])
        #expect(new.items.map(\.id) == ["a"])
        #expect(new.earlier == 2 && new.days == ["2026-12-30": 2])
        #expect(new.unlisted == [.init(path: "B.md", days: ["": 1, "2026-12-30": 2])])
        // Locked later: the numbers go with it.
        #expect(new.removing(paths: ["B.md"]).earlier == 1)
        #expect(new.removing(paths: ["B.md"]).days == ["2026-12-30": 0])
    }
}
