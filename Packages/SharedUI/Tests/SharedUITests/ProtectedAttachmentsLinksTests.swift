import EditorKit
import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

// Protected attachments: reference-style links, the preview after locking, release and recovery of copies.
extension ProtectedAttachmentsTests {
    // MARK: - Reference-style links

    @Test func theDefinitionsOfReferenceLinksCountAsLinksToTheirAttachments() async throws {
        let folder = try TempFolder()
        try folder.write(
            "Ref.md",
            """
            # Ref

            ![scan][pic] and ![short][] and [doc] and [web] and a note[^1].

            [pic]: attachments/pic.png
            [short]: attachments/chart.png "title"
            [doc]: <attachments/my doc.pdf>
            [web]: https://example.com/a.png
            [^1]: see the text.
            """)
        try folder.write("Public.md", "![x][c]\n\n[c]: attachments/chart.png\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        try folder.writeBytes("attachments/chart.png", imageBytes("b"))
        try folder.writeBytes("attachments/my doc.pdf", imageBytes("d"))
        let session = try await start(folder)
        defer { session.stop() }

        let plan = await session.attachmentPlan(forLocking: ["Ref.md"])
        #expect(Set(plan.exclusive) == ["attachments/pic.png", "attachments/my doc.pdf"])
        #expect(plan.shared == [SharedAttachment(path: "attachments/chart.png", notes: ["Public.md"])])

        let report = try await session.lockNote("Ref.md", sharedAttachments: .copy)
        #expect(Set(report.protected) == ["attachments/pic.png.n62lock", "attachments/my doc.pdf.n62lock"])
        #expect(report.copies == ["attachments/chart-2.png.n62lock"])
        #expect(filesContaining(marker + "a", below: folder.url).isEmpty)
        // The definition now names the copy, with the rest of the line as it was.
        try await session.locks.unlock(password: "pw")
        session.open("Ref.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let text = try #require(session.openNote).text
        #expect(text.contains("[short]: attachments/chart-2.png \"title\""))
        #expect(text.contains("[doc]: <attachments/my%20doc.pdf>") || text.contains("[doc]: <attachments/my doc.pdf>"))
    }

    // MARK: - The preview does not keep what it decrypted

    @Test func lockingTheVaultMakesThePreviewLoadAgain() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.show(text: "![[pic.png]]", path: "Other.md")
        let before = host.controller.loadCount
        #expect(session.locks.lock())
        #expect(await eventually { host.controller.loadCount > before })
        let afterLock = host.controller.loadCount
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { host.controller.loadCount > afterLock })
    }

    // MARK: - Attachments are released only with their notes

    @Test func anAttachmentStaysEncryptedWhenItsNoteCouldNotBeUnprotected() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        // The plain name is taken by a newer file: the note stays protected.
        try folder.write("Secret.md", "newer text\n")
        await session.reload()
        _ = try? await session.unlockNotePermanently("Secret.md.n62lock")
        #expect(folder.exists("Secret.md.n62lock"))
        #expect(folder.exists("attachments/pic.png.n62lock") && !folder.exists("attachments/pic.png"))
        #expect(folder.exists("attachments/chart.png.n62lock") && !folder.exists("attachments/chart.png"))
        #expect(filesContaining(marker + "a", below: folder.url).isEmpty)
    }

    // MARK: - A lock with copies that was interrupted is completed whole

    @Test func aLockInterruptedBeforeTheCopiesWereMadeMakesThemAndRedirectsTheLinks() async throws {
        let folder = try folder(shared: true)
        let session = try await start(folder)
        defer { session.stop() }
        let record = try LockJournalRecord.transition(
            .lock,
            items: [
                .init(
                    from: "attachments/chart.png", to: "attachments/chart-2.png.n62lock", mode: .copy,
                    isAttachment: true),
                .init(from: "Secret.md", to: "Secret.md.n62lock"),
            ], device: "mac-test")
        try session.lockJournal.beginPending(
            record, covered: ["Secret.md": ["attachments/pic.png", "attachments/chart.png"]])

        await session.recoverLockTransitions()
        #expect(session.lockJournal.pending().isEmpty)
        #expect(folder.exists("attachments/chart-2.png.n62lock"))
        #expect(try fileBytes(folder, "attachments/chart.png") == Data(imageBytes("b")), "the original stays")
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
        try await session.locks.unlock(password: "pw")
        // Read from the file: opening the note waits for the tree and the watcher, which is not what is tested here.
        let unlocked = try #require(session.locks.currentSession)
        let text = try #require(NoteText.decode(try unlocked.decrypt(fileBytes(folder, "Secret.md.n62lock"))))
        #expect(text.contains("![](attachments/chart-2.png)") && !text.contains("chart.png)"))
    }

    @Test func aCopyAndItsNoteInDifferentPartsOfAnOperationAreRecoveredTogether() async throws {
        let folder = try folder(shared: true)
        let session = try await start(folder)
        defer { session.stop() }
        // Two items per record: the copy and an exclusive attachment in the first one, the note in the second.
        let journal = LockJournalStorage(vaultRoot: folder.url, chunkSize: 2)
        let items: [LockJournalRecord.Item] = [
            .init(
                from: "attachments/chart.png", to: "attachments/chart-2.png.n62lock", mode: .copy, isAttachment: true),
            .init(from: "attachments/pic.png", to: "attachments/pic.png.n62lock", isAttachment: true),
            .init(from: "Secret.md", to: "Secret.md.n62lock"),
        ]
        let records = try VaultSession.beginTransitions(
            journal, .lock, items, vault: session.vault, device: "mac-test")
        #expect(records.count == 2 && journal.pending().count == 2)

        await session.recoverLockTransitions()
        #expect(journal.pending().isEmpty)
        #expect(folder.exists("attachments/chart-2.png.n62lock") && folder.exists("attachments/pic.png.n62lock"))
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
        try await session.locks.unlock(password: "pw")
        // Read from the file: opening the note waits for the tree and the watcher, which is not what is tested here.
        let unlocked = try #require(session.locks.currentSession)
        let text = try #require(NoteText.decode(try unlocked.decrypt(fileBytes(folder, "Secret.md.n62lock"))))
        #expect(text.contains("![](attachments/chart-2.png)") && !text.contains("chart.png)"))
    }

    @Test func anInterruptedUnlockKeepsAnAttachmentEncryptedWhileItsNoteIsStillProtected() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        // The plain name of the note is taken by a newer file, so the recovery cannot unlock the note.
        try folder.write("Secret.md", "newer text\n")
        let journal = LockJournalStorage(vaultRoot: folder.url, chunkSize: 1)
        let items: [LockJournalRecord.Item] = [
            .init(from: "Secret.md.n62lock", to: "Secret.md"),
            .init(from: "attachments/pic.png.n62lock", to: "attachments/pic.png", isAttachment: true),
        ]
        _ = try VaultSession.beginTransitions(journal, .unlock, items, vault: session.vault, device: "mac-test")

        await session.recoverLockTransitions()
        #expect(folder.exists("Secret.md.n62lock") && folder.exists("attachments/pic.png.n62lock"))
        #expect(!folder.exists("attachments/pic.png"))
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Secret.md"), encoding: .utf8) == "newer text\n")
    }

    /// The app ended after the note was decrypted, before its attachments were: without the key the marks stay, and
    /// the unlock of the session finishes the attachments.
    @Test func anUnlockInterruptedBetweenTheNoteAndItsAttachmentsIsFinishedWithTheKey() async throws {
        let folder = try folder()
        let first = try await start(folder)
        try await first.lockNote("Secret.md")
        try await first.locks.unlock(password: "pw")
        // The note is plain again, its attachments are still encrypted.
        let note = "# Secret\n\n\(secret)\n\n![[pic.png]]\n"
        try folder.write("Secret.md", note)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Secret.md.n62lock"))
        let journal = LockJournalStorage(vaultRoot: folder.url)
        let record = try LockJournalRecord.transition(
            .unlock,
            items: [
                .init(from: "Secret.md.n62lock", to: "Secret.md"),
                .init(from: "attachments/pic.png.n62lock", to: "attachments/pic.png", isAttachment: true),
            ], device: "mac-test")
        try journal.beginPending(record)
        first.stop()

        // The next start has no key.
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(folder.exists("attachments/pic.png.n62lock") && !folder.exists("attachments/pic.png"))
        #expect(journal.pending().count == 1, "the marks stay while the attachment waits for the key")

        try await session.locks.unlock(password: "pw")
        await session.recoverLockTransitions()
        #expect(try fileBytes(folder, "attachments/pic.png") == Data(imageBytes("a")))
        #expect(!folder.exists("attachments/pic.png.n62lock"))
        #expect(journal.pending().isEmpty)
    }

    /// The name of a copy was chosen from a snapshot of the tree: a readable file of that name that appeared since is
    /// not the copy, and nothing is written (so no link is redirected to it).
    @Test func aCopyIsRefusedWhenAReadableFileTookItsNameMeanwhile() async throws {
        let folder = try folder(shared: true)
        let session = try await start(folder)
        defer { session.stop() }
        try folder.writeBytes("attachments/chart-2.png", imageBytes("other"))
        let key = try session.locks.publicKey()
        let refused = AttachmentProtection.encryptFreshCopy(
            vault: session.vault, path: "attachments/chart.png", copyName: "chart-2.png", key: key,
            session: session.locks.currentSession)
        #expect(refused == .failure(.destinationExists))
        #expect(!folder.exists("attachments/chart-2.png.n62lock"))
        let free = AttachmentProtection.encryptFreshCopy(
            vault: session.vault, path: "attachments/chart.png", copyName: "chart-3.png", key: key,
            session: session.locks.currentSession)
        #expect(free == .success("attachments/chart-3.png.n62lock"))
    }

    @Test func nothingIsReleasedWhenANoteOfTheBatchCannotBeRead() async throws {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n\n![[pic.png]]\n")
        try folder.write("Private/Two.md", "# Two\n\n![[pic.png]]\n")
        try folder.writeBytes("Private/attachments/pic.png", imageBytes("a"))
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        // One note of the folder is damaged: it stays protected and may link to the shared attachment.
        try folder.write("Private/Two.md.n62lock", "N62LOCK 1\nnot a container\n")
        await session.reload()
        _ = try? await session.unlockFolderPermanently("Private")
        #expect(folder.exists("Private/One.md"), "the readable note of the batch was unlocked")
        #expect(folder.exists("Private/Two.md.n62lock"))
        #expect(folder.exists("Private/attachments/pic.png.n62lock") && !folder.exists("Private/attachments/pic.png"))
        #expect(filesContaining(marker + "a", below: folder.url).isEmpty)
    }

    @Test func aClickOnALinkToAProtectedAttachmentOpensItsProtectedTwin() {
        let tree = TreeItem(
            id: "", name: "v", kind: .folder,
            children: [
                TreeItem(
                    id: "attachments", name: "attachments", kind: .folder,
                    children: [
                        TreeItem(id: "attachments/scan.pdf.n62lock", name: "scan.pdf.n62lock", kind: .attachment),
                        TreeItem(id: "attachments/plain.png", name: "plain.png", kind: .attachment),
                    ]),
                TreeItem(id: "N.md", name: "N.md", kind: .note),
            ])
        #expect(PreviewHost.attachmentPath("attachments/scan.pdf", in: tree) == "attachments/scan.pdf.n62lock")
        #expect(PreviewHost.attachmentPath("attachments/plain.png", in: tree) == "attachments/plain.png")
        #expect(PreviewHost.attachmentPath("attachments/missing.pdf", in: tree) == nil)
        #expect(PreviewHost.attachmentPath("N.md", in: tree) == nil)
    }

    // MARK: - Redirecting links does not overwrite a concurrent change

    @Test func redirectingLinksKeepsAChangeMadeAfterTheNoteWasRead() throws {
        let folder = try TempFolder()
        try folder.write("Ref.md", "![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let vault = try Vault.open(at: folder.url)
        guard case .success(let tree) = VaultSession.scanAll(vault) else { throw CancellationError() }

        // The note is edited (here: by another process) between reading and writing.
        let kept = AttachmentProtection.redirectLinks(
            vault: vault, tree: tree, note: "Ref.md", renames: ["attachments/pic.png": "pic-2.png"],
            beforeWrite: { try? folder.write("Ref.md", "![](attachments/pic.png)\n\nnew paragraph\n") })
        #expect(!kept)
        #expect(try folder.readText("Ref.md") == "![](attachments/pic.png)\n\nnew paragraph\n")

        // Unchanged since it was read: the link is redirected.
        let done = AttachmentProtection.redirectLinks(
            vault: vault, tree: tree, note: "Ref.md", renames: ["attachments/pic.png": "pic-2.png"])
        #expect(done)
        #expect(try folder.readText("Ref.md").contains("attachments/pic-2.png"))
    }

    // MARK: - Completion of `![[`

    @Test func embedCompletionOffersTheNameAProtectedAttachmentIsLinkedBy() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        #expect(folder.exists("attachments/pic.png.n62lock"))
        let context = LinkCompletionContext(
            stage: .note, isEmbed: true, query: "pic", range: NSRange(location: 0, length: 3), trailing: .closing)
        let found = session.linkSuggestions(for: context, from: "Other.md").filter { $0.kind == .attachment }
        #expect(found.map(\.insertText) == ["pic.png"])
        #expect(found.first?.title == "pic.png")
        let target = NoteLinkIndex(root: session.root).resolveAttachment(linkTarget: "pic.png", from: "Other.md")
        #expect(target?.path == "attachments/pic.png.n62lock")
    }

    // MARK: - Export

    @Test func theExporterOpensProtectedImagesOnlyWhileTheVaultIsUnlocked() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        let host = PreviewHost()
        host.attach(session)
        let theme = ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:])
        let exporter = try #require(
            host.makeExporter(session: session, note: "Other.md", text: "![](attachments/pic.png)\n", theme: theme))
        let loader = try #require(exporter.controller.protectedResourceLoader)
        guard case .data = await loader("attachments/pic.png.n62lock") else {
            Issue.record("the unlocked session gives the image")
            return
        }
        #expect(session.locks.lock())
        #expect(await loader("attachments/pic.png.n62lock") == .locked)
    }

    // MARK: - Attachments the Markdown model takes for notes

    @Test func anAttachmentWithALongOrNoExtensionIsProtectedWithItsNote() async throws {
        let folder = try TempFolder()
        try folder.write("Map.md", "# Map\n\n[map](attachments/data.geojson) and [license](attachments/LICENSE)\n")
        try folder.writeBytes("attachments/data.geojson", imageBytes("g"))
        try folder.writeBytes("attachments/LICENSE", imageBytes("l"))
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Map.md"])
        #expect(Set(plan.exclusive) == ["attachments/data.geojson", "attachments/LICENSE"])
        let report = try await session.lockNote("Map.md")
        #expect(Set(report.protected) == ["attachments/data.geojson.n62lock", "attachments/LICENSE.n62lock"])
        #expect(filesContaining(marker + "g", below: folder.url).isEmpty)
        #expect(filesContaining(marker + "l", below: folder.url).isEmpty)
    }

    // MARK: - Rename and move

    @Test func aProtectedAttachmentIsNotRenamedOrMovedWhilePlainLinksCannotFollowIt() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        await session.reload()
        #expect(folder.exists("attachments/pic.png.n62lock"))
        for request in [
            RefactorRequest.rename(path: "attachments/pic.png.n62lock", name: "other.png"),
            RefactorRequest.move(path: "attachments/pic.png.n62lock", folder: "Archive"),
            RefactorRequest.rename(path: "attachments", name: "files"),
        ] {
            await #expect(throws: RefactorError.protectedAttachment) { try await session.planRefactor(request) }
        }
        #expect(folder.exists("attachments/pic.png.n62lock"))
    }

    @Test func trashingAProtectedAttachmentKeepsItEncryptedAndCanBeUndone() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        await session.reload()
        _ = try await session.moveToTrash("attachments/pic.png.n62lock")
        #expect(!folder.exists("attachments/pic.png.n62lock"))
        // Whatever the trash holds is still the encrypted file.
        #expect(filesContaining(marker + "a", below: folder.url).isEmpty)
        try await session.restoreLastTrashed()
        #expect(folder.exists("attachments/pic.png.n62lock"))
        #expect(!folder.exists("attachments/pic.png"))
    }

    @Test func aRedirectedLinkKeepsTheParenthesesOfTheNewNameEncoded() {
        #expect(
            AttachmentProtection.replacingFileName(
                in: "attachments/scan%29.png", with: "scan)-2.png", percentEncoded: true)
                == "attachments/scan%29-2.png")
        #expect(
            AttachmentProtection.replacingFileName(
                in: "attachments/a%20b.png#page=2", with: "a (b)-2.png", percentEncoded: true)
                == "attachments/a%20%28b%29-2.png#page=2")
        // A wikilink is written as it is.
        #expect(
            AttachmentProtection.replacingFileName(in: "scan).png", with: "scan)-2.png", percentEncoded: false)
                == "scan)-2.png")
    }

    /// A wikilink decodes no character reference: `&num;` in it is part of the name, not a fragment.
    @Test func aRedirectedWikilinkKeepsAReferenceInItsName() {
        let tree = AttachmentLinkDestinationTests().tree(with: "a&num;b.png")
        let result = AttachmentProtection.redirectedText(
            "![[a&num;b.png]]\n", of: "Note.md", tree: tree, renames: ["a&num;b.png": "a&num;b-2.png"])
        guard case .rewritten(let text) = result else {
            Issue.record("the link is redirected")
            return
        }
        #expect(text == "![[a&num;b-2.png]]\n")
    }

    /// A `#` written as a character reference starts the fragment as the model reads it: the page is kept.
    @Test func aRedirectedLinkKeepsAFragmentWrittenAsACharacterReference() {
        for separator in ["&#35;", "&num;", "&#x23;"] {
            #expect(
                AttachmentProtection.replacingFileName(
                    in: "attachments/scan.pdf\(separator)page=2", with: "scan-2.pdf", percentEncoded: true,
                    decoded: "attachments/scan.pdf") == "attachments/scan-2.pdf\(separator)page=2")
        }
        #expect(
            AttachmentProtection.replacingFileName(in: "a&#38;b.pdf", with: "c.pdf", percentEncoded: true)
                == "c.pdf")
    }

    /// A readable file that appeared on disk after the tree was read (synchronization, another app) takes its name:
    /// the preview would show it instead of the encrypted twin, so the new protected attachment gets the next name.
    @Test func aProtectedAttachmentSkipsAReadableNameTakenOnDiskMeanwhile() async throws {
        let folder = try lockNotesFolder()
        let outside = try TempFolder()
        try outside.writeBytes("drop.png", imageBytes("drop"))
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        // Not reloaded: the tree does not know the file yet.
        try folder.writeBytes("Private/drop.png", imageBytes("other"))
        let stored = session.importFiles([outside.url.appendingPathComponent("drop.png")], intoFolder: "Private")
        #expect(stored == ["Private/drop-2.png"])
        #expect(folder.exists("Private/drop-2.png.n62lock") && !folder.exists("Private/drop.png.n62lock"))
        #expect(try fileBytes(folder, "Private/drop.png") == Data(imageBytes("other")))
    }

    /// A case-sensitive vault can hold `A.png` and `a.png`: the exact path wins in either order, as the preview
    /// serves that file; protecting the note must not encrypt the other one.
    @Test func anAttachmentPathWithTheExactCaseWins() {
        for order in [["A.png", "a.png.n62lock"], ["a.png.n62lock", "A.png"]] {
            let tree = TreeItem(
                id: "", name: "v", kind: .folder,
                children: [
                    TreeItem(
                        id: "attachments", name: "attachments", kind: .folder,
                        children: order.map { TreeItem(id: "attachments/\($0)", name: $0, kind: .attachment) }),
                    TreeItem(id: "N.md", name: "N.md", kind: .note),
                ])
            let index = NoteLinkIndex(root: tree)
            let lower = "attachments/a.png.n62lock"
            #expect(index.resolveAttachment(linkTarget: "attachments/a.png", from: "N.md")?.path == lower)
            #expect(index.resolveAttachment(linkTarget: "attachments/A.png", from: "N.md")?.path == "attachments/A.png")
            #expect(index.resolveAttachment("attachments/a.png", from: "N.md")?.path == lower)
            #expect(index.resolveAttachment("attachments/A.png", from: "N.md")?.path == "attachments/A.png")
            // A bare name beside the note is that path too, before a name lookup.
            #expect(index.resolveAttachment(linkTarget: "a.png", from: "attachments/N.md")?.path == lower)
            #expect(index.resolveAttachment(linkTarget: "A.png", from: "attachments/N.md")?.path == "attachments/A.png")
        }
    }
}
