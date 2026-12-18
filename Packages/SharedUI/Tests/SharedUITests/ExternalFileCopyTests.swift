import Foundation
import Testing
import VaultKit

@testable import PreviewKit
@testable import SharedUI

@MainActor
@Suite struct ExternalFileCopyTests {
    private func makeModel() -> AppModel {
        AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1))
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func copyToAFolderTakesTheFilesAlongAndRewritesTheLinks() async throws {
        let vault = try TempFolder()
        try vault.write("Projects/a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write(
            "Trip.md",
            "![p](img/pic.png)\n[doc](doc.pdf)\n![[shot.jpg]]\n![gone](missing.png)\n![w](https://x.cz/a.png)\n")
        try outside.write("img/pic.png", "PNG")
        try outside.write("doc.pdf", "PDF")
        try outside.write("attachments/shot.jpg", "JPG")
        let model = makeModel()
        await model.open(folder: vault.url)
        let session = try #require(model.session)
        let original = try text(outside, "Trip.md")
        await session.showExternalFile(outside.url.appendingPathComponent("Trip.md"))
        let card = try #require(session.externalFile)

        let path = try await session.copyExternalFile(card, intoFolder: "Projects").get()
        #expect(path == "Projects/Trip.md")
        let copy = try text(vault, path)
        let lines = copy.split(separator: "\n").map(String.init)
        #expect(lines[0].hasPrefix("![p](attachments/pic-") && lines[0].hasSuffix(".png)"))
        #expect(lines[1].hasPrefix("[doc](attachments/doc-") && lines[1].hasSuffix(".pdf)"))
        #expect(lines[2].hasPrefix("![[shot-") && lines[2].hasSuffix(".jpg]]"))
        #expect(lines[3] == "![gone](missing.png)")
        #expect(lines[4] == "![w](https://x.cz/a.png)")
        let stored = try FileManager.default.contentsOfDirectory(
            atPath: vault.url.appendingPathComponent("Projects/attachments").path)
        #expect(stored.count == 3)
        // The originals stay as they are.
        #expect(try text(outside, "Trip.md") == original)
        #expect(try text(outside, "img/pic.png") == "PNG")
        #expect(session.externalFile == nil)
        #expect(await eventually { session.openNote?.path == path })
    }

    @Test func copyToInboxTakesTheFilesAlongToo() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Trip.md", "![p](pic.png)\n")
        try outside.write("pic.png", "PNG")
        let model = makeModel()
        await model.open(folder: vault.url)
        let session = try #require(model.session)
        await session.showExternalFile(outside.url.appendingPathComponent("Trip.md"))

        let path = try await session.copyExternalFileToInbox().get()
        let copy = try text(vault, path)
        #expect(copy.hasPrefix("![p](attachments/pic-"))
        let folder = VaultPath.parent(of: path)
        let stored = try FileManager.default.contentsOfDirectory(
            atPath: vault.url.appendingPathComponent(VaultPath.join(folder, "attachments")).path)
        #expect(stored.count == 1)
    }

    @Test func aDiagramAndACSVAreCopiedWithoutAttachments() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        let csv = Data("a,b\n![](pic.png),2\n".utf8)
        try csv.write(to: outside.url.appendingPathComponent("data.csv"))
        try outside.write("pic.png", "PNG")
        let model = makeModel()
        await model.open(folder: vault.url)
        let session = try #require(model.session)
        await session.showExternalFile(outside.url.appendingPathComponent("data.csv"))
        let card = try #require(session.externalFile)

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        #expect(try Data(contentsOf: vault.url.appendingPathComponent(path)) == csv)
        #expect(!FileManager.default.fileExists(atPath: vault.url.appendingPathComponent("attachments").path))
    }

    @Test func aCopyIntoAnotherVaultOpensItThereAndClosesTheCard() async throws {
        let first = try TempFolder()
        try first.write("a.md", "# A\n")
        let second = try TempFolder()
        try second.write("Work/b.md", "# B\n")
        let outside = try TempFolder()
        try outside.write("Note.md", "![p](pic.png)\n")
        try outside.write("pic.png", "PNG")
        let one = makeModel()
        let two = makeModel()
        await one.open(folder: first.url)
        await two.open(folder: second.url)
        let source = try #require(one.session)
        let target = try #require(two.session)
        let opener = NoteLinkOpener()
        opener.register(one)
        opener.register(two)
        await source.showExternalFile(outside.url.appendingPathComponent("Note.md"))
        let card = try #require(source.externalFile)

        let failure = await opener.copyExternalFile(card, from: source, toVault: target.vault.id, folder: "Work")
        #expect(failure == nil)
        #expect(source.externalFile == nil)
        #expect(try text(second, "Work/Note.md").hasPrefix("![p](attachments/pic-"))
        #expect(!FileManager.default.fileExists(atPath: first.url.appendingPathComponent("Note.md").path))
        #expect(await eventually { target.openNote?.path == "Work/Note.md" })
    }

    @Test func thePreviewOfACardReadsImagesOnlyFromTheFolderOfTheFile() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Sub/Note.md", "![](pic.png) ![](../secret.png)")
        try outside.write("Sub/pic.png", "PNG")
        try outside.write("secret.png", "S")
        let model = makeModel()
        await model.open(folder: vault.url)
        let session = try #require(model.session)
        let host = PreviewHost()
        host.attach(session)
        let folder = outside.url.appendingPathComponent("Sub")

        host.isolate(true, readingFrom: folder)
        #expect(host.controller.vaultRoot?.path == folder.resolvingSymlinksInPath().path)
        let root = try #require(host.controller.vaultRoot)
        func resolution(_ path: String) -> PreviewSchemeHandler.Resolution {
            PreviewSchemeHandler.resolve(
                url: URL(string: "note62://vault/" + path)!, appRoot: root, vaultRoot: root)
        }
        // A protected attachment of the vault is never decrypted into the page of the card.
        #expect(host.controller.protectedResourceLoader == nil)
        host.isolate(false)
        #expect(host.controller.protectedResourceLoader != nil)
        host.isolate(true, readingFrom: folder)
        guard case .file = resolution("pic.png") else {
            Issue.record("the image next to the file must be read")
            return
        }
        guard case .file = resolution("../secret.png") else { return }
        Issue.record("a path above the folder of the file must not be read")
    }

    @Test func aFailedCopyIsShownByTheWindowThatKeepsTheTargetWhenTheCardIsGone() async throws {
        let first = try TempFolder()
        try first.write("a.md", "# A\n")
        let second = try TempFolder()
        try second.write("Work/b.md", "# B\n")
        let outside = try TempFolder()
        try outside.write("Note.md", "# Note\n")
        let one = makeModel()
        let two = makeModel()
        await one.open(folder: first.url)
        await two.open(folder: second.url)
        let source = try #require(one.session)
        let target = try #require(two.session)
        let opener = NoteLinkOpener()
        opener.register(one)
        opener.register(two)
        await source.showExternalFile(outside.url.appendingPathComponent("Note.md"))
        let card = try #require(source.externalFile)
        let work = second.url.appendingPathComponent("Work")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: work.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.path) }

        // The card is still shown: the failure goes on the card.
        let failure = await opener.copyExternalFile(card, from: source, toVault: target.vault.id, folder: "Work")
        #expect(failure == .copyFailed(name: "Note.md"))
        #expect(card.copyFailure == failure)
        #expect(two.fileFailure == nil)

        // The card is gone (the window switched its vault): the window of the target shows it.
        source.closeExternalFile()
        card.copyFailure = nil
        await opener.copyExternalFile(card, from: source, toVault: target.vault.id, folder: "Work")
        #expect(card.copyFailure == nil)
        #expect(two.fileFailure == .copyFailed(name: "Note.md"))
    }

    @Test func theTargetFoldersAndTheDefaultFollowTheTree() async throws {
        let vault = try TempFolder()
        try vault.write("Projects/Deep/x.md", "# X\n")
        try vault.write("Projects/attachments/p.png", "x")
        try vault.write("Projects/a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: vault.url)
        let session = try #require(model.session)
        #expect(session.defaultCopyFolder == "")
        session.selection = "Projects/a.md"
        #expect(session.defaultCopyFolder == "Projects")
        session.selection = "Projects/Deep"
        #expect(session.defaultCopyFolder == "Projects/Deep")
        let folders = session.copyTargetFolders
        #expect(folders.map(\.path) == ["", "Projects", "Projects/Deep"])
        #expect(folders.map(\.depth) == [0, 1, 2])
    }
}
