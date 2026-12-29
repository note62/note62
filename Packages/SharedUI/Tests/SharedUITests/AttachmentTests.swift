import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

private let moment: Date = {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = 12
    parts.day = 10
    parts.hour = 15
    parts.minute = 30
    return Calendar.gregorianLocal.date(from: parts) ?? Date()
}()

@Suite struct AttachmentNamingTests {
    @Test func stampIsYearMonthDayHourMinute() {
        #expect(AttachmentNaming.stamp(moment) == "2026-12-10-1530")
    }

    @Test func sanitizingDropsCharactersThatBreakLinks() {
        #expect(AttachmentNaming.sanitized("a[b]#c^d|e\\f/g:h*i?j\"k<l>m") == "abcdefghijklm")
        #expect(AttachmentNaming.sanitized("  ..hidden  ") == "hidden")
        #expect(AttachmentNaming.sanitized("[]#") == "Attachment")
        #expect(AttachmentNaming.sanitized("Příloha č. 1") == "Příloha č. 1")
    }

    @Test func nameHasBaseStampAndExtension() {
        let name = AttachmentNaming.uniqueName(base: "Ararat", fileExtension: "jpg", date: moment) { _ in false }
        #expect(name == "Ararat-2026-12-10-1530.jpg")
    }

    @Test func collisionsGetANumberBeforeTheExtension() {
        var taken: Set<String> = ["ararat-2026-12-10-1530.jpg", "ararat-2026-12-10-1530-2.jpg"]
        let name = AttachmentNaming.uniqueName(base: "Ararat", fileExtension: "jpg", date: moment) {
            taken.contains($0)
        }
        #expect(name == "Ararat-2026-12-10-1530-3.jpg")
        taken.insert("ararat-2026-12-10-1530-3.jpg")
        #expect(taken.count == 3)
    }

    @Test func aFileWithoutExtensionHasNoDot() {
        let name = AttachmentNaming.uniqueName(base: "LICENSE", fileExtension: "", date: moment) { _ in false }
        #expect(name == "LICENSE-2026-12-10-1530")
    }

    @Test func extensionIsLowerCaseAlphanumeric() {
        #expect(AttachmentNaming.cleanExtension("JPG") == "jpg")
        #expect(AttachmentNaming.cleanExtension("p/n g") == "png")
    }

    @Test func kindsFollowTheExtension() {
        #expect(AttachmentKind(fileName: "a.PNG") == .image)
        #expect(AttachmentKind(fileName: "a.svg") == .image)
        #expect(AttachmentKind(fileName: "a.pdf") == .pdf)
        #expect(AttachmentKind(fileName: "a.docx") == .other)
        #expect(AttachmentKind(fileName: "a.docx").hasPreview == false)
    }
}

@Suite struct AttachmentLinkTests {
    @Test func wikilinkUsesTheNameOnly() {
        let text = AttachmentLink.text(for: "A/attachments/x-1.png", from: "A/B/n.md", style: .wikilink)
        #expect(text == "![[x-1.png]]")
    }

    @Test func markdownImageIsRelativeToTheNote() {
        #expect(
            AttachmentLink.text(for: "A/attachments/x.png", from: "A/n.md", style: .markdown)
                == "![](attachments/x.png)")
        #expect(
            AttachmentLink.text(for: "attachments/x.png", from: "A/B/n.md", style: .markdown)
                == "![](../../attachments/x.png)")
        #expect(
            AttachmentLink.text(for: "A/attachments/x.png", from: "n.md", style: .markdown)
                == "![](A/attachments/x.png)")
    }

    @Test func markdownLinkForOtherFilesEncodesSpaces() {
        let text = AttachmentLink.text(for: "attachments/Moje fotky.pdf", from: "n.md", style: .markdown)
        #expect(text == "[Moje fotky.pdf](attachments/Moje%20fotky.pdf)")
    }
}

@MainActor @Suite struct AttachmentSessionTests {
    private func makeFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\n")
        try folder.write("Projects/Garden/Plan.md", "# Plan\n")
        return folder
    }

    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeSession(folder)
        session.now = { moment }
        return session
    }

    @Test func pastedImageGoesNextToTheNoteNamedAfterIt() async throws {
        let folder = try makeFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let stored = session.storeAttachments(
            [.image(bytes, fileExtension: "png")], forNote: "Projects/Garden/Plan.md")
        #expect(stored == ["Projects/Garden/attachments/Plan-2026-12-10-1530.png"])
        let written = try Data(contentsOf: folder.url.appendingPathComponent(stored[0]))
        #expect(written == bytes)
        #expect(session.root.item(at: stored[0])?.kind == .attachment)
        #expect(session.attachmentFailure == nil)
    }

    @Test func sameMinuteGetsANumberAndNamesAreUniqueInTheWholeVault() async throws {
        let folder = try makeFolder()
        // The name is taken in another folder of the vault.
        try folder.write("Elsewhere/attachments/Plan-2026-12-10-1530.png")
        let session = try await session(folder)
        defer { session.stop() }
        let first = session.storeAttachments(
            [.image(Data([1]), fileExtension: "png")], forNote: "Projects/Garden/Plan.md")
        let second = session.storeAttachments(
            [.image(Data([2]), fileExtension: "png")], forNote: "Projects/Garden/Plan.md")
        #expect(first == ["Projects/Garden/attachments/Plan-2026-12-10-1530-2.png"])
        #expect(second == ["Projects/Garden/attachments/Plan-2026-12-10-1530-3.png"])
    }

    @Test func aNameTakenOnDiskButNotYetInTheTreeIsSkipped() async throws {
        let folder = try makeFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try folder.write("attachments/Inbox-2026-12-10-1530.png", "other")
        let stored = session.storeAttachments([.image(Data([1]), fileExtension: "png")], forNote: "Inbox.md")
        #expect(stored == ["attachments/Inbox-2026-12-10-1530-2.png"])
        let old = try String(
            contentsOf: folder.url.appendingPathComponent("attachments/Inbox-2026-12-10-1530.png"), encoding: .utf8)
        #expect(old == "other")
    }

    @Test func droppedFileKeepsItsNameAndExtensionAndTheOriginalStays() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        try outside.write("Ararat [foto].JPG", "jpeg bytes")
        let session = try await session(folder)
        defer { session.stop() }
        let stored = session.storeAttachments(
            [.file(outside.url.appendingPathComponent("Ararat [foto].JPG"))], forNote: "Inbox.md")
        #expect(stored == ["attachments/Ararat foto-2026-12-10-1530.jpg"])
        #expect(outside.exists("Ararat [foto].JPG"))
        let copy = try String(contentsOf: folder.url.appendingPathComponent(stored[0]), encoding: .utf8)
        #expect(copy == "jpeg bytes")
    }

    @Test func linksFollowTheStyleOfTheVault() async throws {
        let folder = try makeFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let source = AttachmentSource.image(Data([1]), fileExtension: "png")
        #expect(
            session.attachmentLinks(for: [source], inNote: "Projects/Garden/Plan.md")
                == "![[Plan-2026-12-10-1530.png]]")
        session.attachmentLinkStyle = .markdown
        #expect(
            session.attachmentLinks(for: [source], inNote: "Projects/Garden/Plan.md")
                == "![](attachments/Plan-2026-12-10-1530-2.png)")
    }

    @Test func severalFilesGiveOneLinkPerLine() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        try outside.write("a.pdf")
        try outside.write("b.pdf")
        let session = try await session(folder)
        defer { session.stop() }
        let sources = ["a.pdf", "b.pdf"].map { AttachmentSource.file(outside.url.appendingPathComponent($0)) }
        #expect(
            session.attachmentLinks(for: sources, inNote: "Inbox.md")
                == "![[a-2026-12-10-1530.pdf]]\n![[b-2026-12-10-1530.pdf]]")
    }

    @Test func pickedFilesAreShownInThePageOrLinked() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        for name in ["a.png", "b.pdf", "c.zip"] { try outside.write(name, "x") }
        let session = try await session(folder)
        defer { session.stop() }
        let urls = ["a.png", "b.pdf", "c.zip"].map { outside.url.appendingPathComponent($0) }
        // in the page: images and PDFs are embedded, the archive is only a link
        #expect(
            session.attachmentLinks(forPicked: urls, inNote: "Inbox.md", mode: .embed)
                == "![[a-2026-12-10-1530.png]]\n![[b-2026-12-10-1530.pdf]]\n[[c-2026-12-10-1530.zip]]")
        // as links: all three, nothing embedded
        #expect(
            session.attachmentLinks(forPicked: urls, inNote: "Inbox.md", mode: .link)
                == "[[a-2026-12-10-1530-2.png]]\n[[b-2026-12-10-1530-2.pdf]]\n[[c-2026-12-10-1530-2.zip]]")
        session.attachmentLinkStyle = .markdown
        #expect(
            session.attachmentLinks(forPicked: urls, inNote: "Inbox.md", mode: .link)
                == "[a-2026-12-10-1530-3.png](attachments/a-2026-12-10-1530-3.png)\n"
                + "[b-2026-12-10-1530-3.pdf](attachments/b-2026-12-10-1530-3.pdf)\n"
                + "[c-2026-12-10-1530-3.zip](attachments/c-2026-12-10-1530-3.zip)")
    }

    @Test func theChoiceIsOnlyOfferedForImagesAndPDFs() {
        #expect(AttachmentInsertMode.isOffered(forFileNames: ["a.zip", "b.PNG"]))
        #expect(AttachmentInsertMode.isOffered(forFileNames: ["a.pdf"]))
        #expect(!AttachmentInsertMode.isOffered(forFileNames: ["a.zip", "b.docx"]))
        #expect(!AttachmentInsertMode.isOffered(forFileNames: []))
    }

    @Test func theQuestionIsAskedOnlyWhenTheSettingSaysAsk() {
        let files = ["a.png", "b.zip"]
        #expect(AttachmentInsertPreference.ask.decision(forFileNames: files) == .ask)
        #expect(AttachmentInsertPreference.embed.decision(forFileNames: files) == .use(.embed))
        #expect(AttachmentInsertPreference.link.decision(forFileNames: files) == .use(.link))
        // Files that cannot be shown are linked and never asked about, whatever the setting.
        for preference in AttachmentInsertPreference.allCases {
            #expect(preference.decision(forFileNames: ["b.zip"]) == .use(.link))
        }
    }

    @Test func theSettingIsAskByDefaultAndIgnoresUnknownValues() throws {
        let scratch = TestDefaults("AttachmentInsertPreferenceTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(AttachmentInsertPreference.current(in: defaults) == .ask)
        defaults.set("embed", forKey: AttachmentInsertPreference.defaultsKey)
        #expect(AttachmentInsertPreference.current(in: defaults) == .embed)
        defaults.set("nonsense", forKey: AttachmentInsertPreference.defaultsKey)
        #expect(AttachmentInsertPreference.current(in: defaults) == .ask)
    }

    @Test func theChoiceIsRememberedAsTheDefault() throws {
        let scratch = TestDefaults("AttachmentInsertModeTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(AttachmentInsertMode.remembered(in: defaults) == .embed)
        AttachmentInsertMode.link.remember(in: defaults)
        #expect(AttachmentInsertMode.remembered(in: defaults) == .link)
    }

    @Test func aFolderIsAFailureAndNothingIsStored() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        try outside.write("Dir/x.txt")
        let session = try await session(folder)
        defer { session.stop() }
        let text = session.attachmentLinks(
            for: [.file(outside.url.appendingPathComponent("Dir"))], inNote: "Inbox.md")
        #expect(text == nil)
        #expect(session.attachmentFailure?.name == "Dir")
        #expect(!folder.exists("attachments"))
    }

    @Test func aMissingFileIsAFailure() async throws {
        let folder = try makeFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let missing = folder.url.appendingPathComponent("nope.png")
        #expect(session.storeAttachments([.file(missing)], forNote: "Inbox.md").isEmpty)
        #expect(session.attachmentFailure?.name == "nope.png")
    }

    @Test func theEditorOfTheOpenNoteGetsTheProvider() async throws {
        let folder = try makeFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.select("Inbox.md")
        #expect(await eventually { session.openNote != nil })
        let editor = try #require(session.openNote?.editor)
        let edit = try #require(
            editor.attachmentEdit(
                for: .image(Data([9]), fileExtension: "png"), replacing: NSRange(location: 0, length: 0)))
        #expect(edit.replacement == "![[Inbox-2026-12-10-1530.png]]")
        #expect(folder.exists("attachments/Inbox-2026-12-10-1530.png"))
    }

    // MARK: Tree

    @Test func filesDroppedOnAFolderAreCopiedIntoItAndCollisionsGetANumber() async throws {
        let folder = try makeFolder()
        try folder.write("Projects/doc.pdf", "old")
        let outside = try TempFolder()
        try outside.write("doc.pdf", "new")
        let session = try await session(folder)
        defer { session.stop() }
        let url = outside.url.appendingPathComponent("doc.pdf")
        let first = session.importFiles([url], intoFolder: "Projects")
        #expect(first == ["Projects/doc-2.pdf"])
        #expect(session.importFiles([url], intoFolder: "Projects") == ["Projects/doc-3.pdf"])
        let old = try String(contentsOf: folder.url.appendingPathComponent("Projects/doc.pdf"), encoding: .utf8)
        #expect(old == "old")
        #expect(session.root.item(at: "Projects/doc-2.pdf")?.kind == .attachment)
        #expect(session.selection == "Projects/doc-3.pdf")
        #expect(session.isExpanded("Projects"))
        #expect(outside.exists("doc.pdf"))
    }

    @Test func filesDroppedOnTheRootGoIntoTheRoot() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        try outside.write("note.md", "# N\n")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.importFiles([outside.url.appendingPathComponent("note.md")], intoFolder: "") == ["note.md"])
        #expect(session.root.item(at: "note.md")?.kind == .note)
    }

    @Test func aDroppedFileGetsNoLeadingDotAndNoCharactersThatBreakLinks() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        try outside.write(".hidden.txt", "x")
        try outside.write("a[b]#c.pdf", "x")
        let session = try await session(folder)
        defer { session.stop() }
        let urls = [".hidden.txt", "a[b]#c.pdf"].map { outside.url.appendingPathComponent($0) }
        #expect(session.importFiles(urls, intoFolder: "") == ["hidden.txt", "abc.pdf"])
    }

    @Test func aFileThatIsTooBigIsRefusedInsteadOfBeingReadOnTheMainThread() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        try outside.write("big.bin", "x")
        let handle = try FileHandle(forWritingTo: outside.url.appendingPathComponent("big.bin"))
        try handle.truncate(atOffset: UInt64(VaultSession.maxAttachmentSize) + 1)
        try handle.close()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.importFiles([outside.url.appendingPathComponent("big.bin")], intoFolder: "").isEmpty)
        #expect(session.attachmentFailure?.name == "big.bin")
    }

    @Test func aDropOnAMissingFolderIsIgnored() async throws {
        let folder = try makeFolder()
        let outside = try TempFolder()
        try outside.write("a.pdf")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.importFiles([outside.url.appendingPathComponent("a.pdf")], intoFolder: "Nope").isEmpty)
    }

    @Test func aPreviewableAttachmentOpensInsteadOfTheNoteAndANoteClosesIt() async throws {
        let folder = try makeFolder()
        try folder.write("pic.png")
        try folder.write("data.zip")
        let session = try await session(folder)
        defer { session.stop() }
        session.select("Inbox.md")
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        session.select("pic.png")
        #expect(session.openAttachmentPath == "pic.png")
        #expect(session.openNote?.path == "Inbox.md")  // the note stays loaded
        session.select("data.zip")
        #expect(session.openAttachmentPath == "pic.png")  // no preview: the app hands it to the system
        session.select("Projects/Garden/Plan.md")
        #expect(session.openAttachmentPath == nil)
    }

    @Test func theShownAttachmentClosesWhenItIsDeleted() async throws {
        let folder = try makeFolder()
        try folder.write("pic.png")
        let session = try await session(folder)
        defer { session.stop() }
        session.select("pic.png")
        try folder.remove("pic.png")
        #expect(await eventually { session.openAttachmentPath == nil })
    }

    @Test func attachmentFoldersAreHiddenUnlessShown() async throws {
        let folder = try makeFolder()
        try folder.write("Projects/attachments/pic.png")
        let session = try await session(folder)
        defer { session.stop() }
        session.setExpanded("Projects", true)
        #expect(rowIDs(session).contains("Projects/Garden"))
        #expect(!rowIDs(session).contains("Projects/attachments"))
        session.showsAttachmentFolders = true
        #expect(rowIDs(session).contains("Projects/attachments"))
    }

    @Test func showingAttachmentFoldersIsOffByDefaultAndKeptPerVault() async throws {
        let scratch = TestDefaults("AttachmentFoldersTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        let folder = try makeFolder()
        try folder.write("Projects/attachments/pic.png")
        let other = try makeFolder()

        func open(_ folder: TempFolder) async throws -> VaultSession {
            let session = VaultSession(
                vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
                preferences: defaults)
            await session.start()
            return session
        }

        let first = try await open(folder)
        #expect(!first.showsAttachmentFolders)
        first.showsAttachmentFolders = true
        first.stop()

        let reopened = try await open(folder)
        defer { reopened.stop() }
        #expect(reopened.showsAttachmentFolders)
        reopened.setExpanded("Projects", true)
        #expect(rowIDs(reopened).contains("Projects/attachments"))

        let unrelated = try await open(other)
        defer { unrelated.stop() }
        #expect(!unrelated.showsAttachmentFolders)

        // A second window of the same vault follows a change made in the first one.
        let sibling = try await open(folder)
        defer { sibling.stop() }
        reopened.showsAttachmentFolders = false
        #expect(!sibling.showsAttachmentFolders)
        sibling.showsAttachmentFolders = true
        #expect(reopened.showsAttachmentFolders)
        #expect(!unrelated.showsAttachmentFolders)
        reopened.showsAttachmentFolders = false
        #expect(!sibling.showsAttachmentFolders)
        let again = try await open(folder)
        defer { again.stop() }
        #expect(!again.showsAttachmentFolders)
    }

    @Test func aFolderWithOnlyAttachmentFoldersHasNothingToExpand() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/attachments/pic.png")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.rows.first?.isExpandable == false)
        session.showsAttachmentFolders = true
        #expect(session.rows.first?.isExpandable == true)
    }

    @Test func linkIndexResolvesAttachmentsByNameAndPath() async throws {
        let folder = try makeFolder()
        try folder.write("Projects/Garden/attachments/Plan-1.png")
        try folder.write("Projects/Other/attachments/Plan-1.png")
        let session = try await session(folder)
        defer { session.stop() }
        let index = NoteLinkIndex(root: session.root)
        let nearest = index.resolveAttachment("Plan-1.png", from: "Projects/Garden/Plan.md")
        #expect(nearest?.path == "Projects/Garden/attachments/Plan-1.png")
        let byPath = index.resolveAttachment("Other/attachments/plan-1.PNG", from: "Inbox.md")
        #expect(byPath?.path == "Projects/Other/attachments/Plan-1.png")
        #expect(index.resolveAttachment("missing.png", from: "Inbox.md") == nil)
        let exact = index.resolveAttachment("Projects/Garden/attachments/plan-1.png", from: "Projects/Other/X.md")
        #expect(exact?.path == "Projects/Garden/attachments/Plan-1.png")
        let rooted = index.resolveAttachment("/Projects/Garden/attachments/Plan-1.png", from: "Projects/Other/X.md")
        #expect(rooted?.path == "Projects/Garden/attachments/Plan-1.png")
        #expect(index.resolve("/Projects/Garden/plan.md", from: "Inbox.md")?.path == "Projects/Garden/Plan.md")
        let targets = index.targets(from: "Projects/Garden/Plan.md")
        #expect(targets["Plan-1.png"]?.path == "Projects/Garden/attachments/Plan-1.png")
        #expect(targets["Plan"]?.path == "Projects/Garden/Plan.md")
    }
}
