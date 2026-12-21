import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// "Copy to Inbox" and "Copy to…" take the local files a note links to along (#787, docs/05).
@MainActor
@Suite(.serialized) struct ExternalAttachmentsCopyTests {
    private func makeModel() -> AppModel {
        AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1))
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func session(for vault: TempFolder, showing note: URL) async throws -> (VaultSession, ExternalFileCard) {
        let model = makeModel()
        await model.open(folder: vault.url)
        let session = try #require(model.session)
        await session.showExternalFile(note)
        return (session, try #require(session.externalFile))
    }

    private func attachments(in vault: TempFolder, _ folder: String = "attachments") -> [String] {
        let url = vault.url.appendingPathComponent(folder)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    @Test func theFilesOfLinksAreCopiedAndTheLinksPointToThem() async throws {
        let vault = try TempFolder()
        try vault.write("Projects/a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write(
            "Trip.md",
            "![p](img/pic.png) [doc](doc.pdf#page=2) ![[shot.jpg|200]] ![r][ref] [web](https://a.cz/x.png)\n"
                + "\n[ref]: img/pic.png\n")
        try outside.write("img/pic.png", "PNG")
        try outside.write("doc.pdf", "PDF")
        try outside.write("shot.jpg", "JPG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("Trip.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "Projects").get()
        let copied = attachments(in: vault, "Projects/attachments")
        #expect(copied.count == 3)
        let pic = try #require(copied.first { $0.hasPrefix("pic-") })
        let doc = try #require(copied.first { $0.hasPrefix("doc-") })
        let shot = try #require(copied.first { $0.hasPrefix("shot-") })
        #expect(
            try withoutNewID(text(vault, path))
                == "![p](attachments/\(pic)) [doc](attachments/\(doc)#page=2) ![[\(shot)|200]] ![r][ref]"
                + " [web](https://a.cz/x.png)\n\n[ref]: attachments/\(pic)\n")
        #expect(try text(vault, "Projects/attachments/\(pic)") == "PNG")
        // The original is not touched.
        #expect(try text(outside, "Trip.md").contains("img/pic.png"))
    }

    @Test func aFileLinkedTwiceIsCopiedOnce() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](p.png) ![[p.png]] ![](./p.png)\n")
        try outside.write("p.png", "PNG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        let copied = attachments(in: vault)
        #expect(copied.count == 1)
        let one = copied[0]
        #expect(try withoutNewID(text(vault, path)) == "![](attachments/\(one)) ![[\(one)]] ![](attachments/\(one))\n")
    }

    @Test func linksInCodeAndLinksToMissingOrOutsideFilesStay() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        let body =
            "`![a](a.png)`\n\n    ![b](b.png)\n\n```\n![[c.png]]\n```\n"
            + "![m](missing.png) ![o](../up.png) ![/](/etc/hosts)\n"
        try outside.write("Sub/N.md", body)
        for name in ["Sub/a.png", "Sub/b.png", "Sub/c.png", "up.png"] { try outside.write(name, "x") }
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("Sub/N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        #expect(try withoutNewID(text(vault, path)) == body)
        #expect(attachments(in: vault).isEmpty)
    }

    @Test func aNameWithSpacesIsEncodedRelativeToTheCopy() async throws {
        let vault = try TempFolder()
        try vault.write("Deep/a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](<my pic.png>)\n")
        try outside.write("my pic.png", "PNG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "Deep").get()
        let copied = try #require(attachments(in: vault, "Deep/attachments").first)
        #expect(
            try withoutNewID(text(vault, path))
                == "![](<attachments/\(copied.replacingOccurrences(of: " ", with: "%20"))>)\n")
    }

    @Test func aFolderNamedLikeAFileKeepsItsLinkAndTheOthersAreCopied() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](ok.png) ![](gone.png)\n")
        try outside.write("ok.png", "PNG")
        // A folder is no file: the link stays.
        try FileManager.default.createDirectory(
            at: outside.url.appendingPathComponent("gone.png"), withIntermediateDirectories: true)
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        let copied = try #require(attachments(in: vault).first)
        #expect(try withoutNewID(text(vault, path)) == "![](attachments/\(copied)) ![](gone.png)\n")
    }

    @Test func aCSVTakesNothingAlong() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("d.csv", "![](p.png),1\n")
        try outside.write("p.png", "PNG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("d.csv"))

        _ = try await session.copyExternalFile(card, intoFolder: "").get()
        #expect(attachments(in: vault).isEmpty)
    }

    @Test func theFolderIsAskedForOnlyWhenItCannotBeRead() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](p.png)\n")
        try outside.write("p.png", "PNG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))
        var asked = 0
        NoteLinkOpener.shared.folderAccessRequest = { _ in
            asked += 1
            return nil
        }
        defer { NoteLinkOpener.shared.folderAccessRequest = nil }

        _ = try await session.copyExternalFile(card, intoFolder: "").get()
        // The folder is readable (no sandbox in the tests): nobody is asked.
        #expect(asked == 0)
        #expect(attachments(in: vault).count == 1)
    }

    @Test func anUnreadableFolderIsAskedForAndTheFilesAreCopiedWhenTheUserAllows() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](p.png)\n")
        try outside.write("p.png", "PNG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))
        let folder = outside.url
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        var asked: [URL] = []
        NoteLinkOpener.shared.folderAccessRequest = { url in
            asked.append(url)
            // The user allows: the folder can be read from now on.
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            return url
        }
        defer { NoteLinkOpener.shared.folderAccessRequest = nil }

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        #expect(asked.count == 1)
        let copied = try #require(attachments(in: vault).first)
        #expect(try withoutNewID(text(vault, path)) == "![](attachments/\(copied))\n")
    }

    @Test func anAttachmentOfANoteCopiedIntoALockedFolderIsEncrypted() async throws {
        let vault = try TempFolder()
        try vault.write("Private/a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](p.png)\n")
        try outside.write("p.png", "PNG-PLAIN-BYTES")
        let session = try await makeLockSession(vault, services: lockServices())
        defer { session.stop() }
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        await session.showExternalFile(outside.url.appendingPathComponent("N.md"))
        let card = try #require(session.externalFile)

        _ = try await session.copyExternalFile(card, intoFolder: "Private").get()
        let stored = attachments(in: vault, "Private/attachments")
        #expect(stored.count == 1)
        #expect(stored.allSatisfy { $0.hasSuffix(".n62lock") })
        for name in stored {
            let data = try Data(contentsOf: vault.url.appendingPathComponent("Private/attachments/\(name)"))
            #expect(data.range(of: Data("PNG-PLAIN-BYTES".utf8)) == nil)
        }
    }

    @Test func frontmatterIsNotRewritten() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        let body = "---\ntitle: \"[Logo](logo.png)\"\n---\n"
        try outside.write("N.md", body)
        try outside.write("logo.png", "PNG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        #expect(try withoutNewID(text(vault, path)) == body)
        #expect(attachments(in: vault).isEmpty)
    }

    @Test func aFragmentBehindACharacterReferenceKeepsItsPlace() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "[d](doc&#46;pdf#page=3)\n")
        try outside.write("doc.pdf", "PDF")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        let copied = try #require(attachments(in: vault).first)
        #expect(try withoutNewID(text(vault, path)) == "[d](attachments/\(copied)#page=3)\n")
    }

    @Test func twoSpellingsOfOneFileAreOneCopyAndTwoFilesAreTwo() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](Pic.png) ![](pic.png) ![](Other.png) ![](other.png)\n")
        try outside.write("Pic.png", "BIG")
        try outside.write("Other.png", "ONE")
        // On a volume that tells the case apart `other.png` is another file.
        try outside.write("other.png", "TWO")
        let files = try FileManager.default.contentsOfDirectory(atPath: outside.url.path).filter {
            $0.hasSuffix(".png")
        }
        let caseSensitive = files.count == 3
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))

        _ = try await session.copyExternalFile(card, intoFolder: "").get()
        // `Pic.png` and `pic.png` are one file or (when `pic.png` is missing) a link that stays; the pair `Other` and
        // `other` is two files only on a volume that tells the case apart.
        #expect(attachments(in: vault).count == (caseSensitive ? 3 : 2))
    }

    @Test func aSymbolicLinkInsideTheFolderIsFollowedAndOneLeadingOutIsNot() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        let elsewhere = try TempFolder()
        try elsewhere.write("secret.png", "SECRET")
        try outside.write("real/p.png", "PNG")
        try outside.write("N.md", "![](link.png) ![](leak.png)\n")
        let fileManager = FileManager.default
        try fileManager.createSymbolicLink(
            at: outside.url.appendingPathComponent("link.png"),
            withDestinationURL: outside.url.appendingPathComponent("real/p.png"))
        try fileManager.createSymbolicLink(
            at: outside.url.appendingPathComponent("leak.png"),
            withDestinationURL: elsewhere.url.appendingPathComponent("secret.png"))
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        let copied = try #require(attachments(in: vault).first)
        #expect(attachments(in: vault).count == 1)
        #expect(try withoutNewID(text(vault, path)) == "![](attachments/\(copied)) ![](leak.png)\n")
        #expect(try text(vault, "attachments/\(copied)") == "PNG")
    }

    @Test func aSymbolicLinkIntoASiblingThatDiffersInCaseIsNotFollowed() async throws {
        let parent = try TempFolder()
        try parent.write("Notes/N.md", "![](link.png)\n")
        try parent.write("NOTES/secret.png", "SECRET")
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let names = try FileManager.default.contentsOfDirectory(atPath: parent.url.path)
        // On a volume that does not tell the case apart the two folders are one: nothing to test.
        guard names.count == 2 else { return }
        try FileManager.default.createSymbolicLink(
            at: parent.url.appendingPathComponent("Notes/link.png"),
            withDestinationURL: parent.url.appendingPathComponent("NOTES/secret.png"))
        let (session, card) = try await session(for: vault, showing: parent.url.appendingPathComponent("Notes/N.md"))

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        #expect(try withoutNewID(text(vault, path)) == "![](link.png)\n")
        #expect(attachments(in: vault).isEmpty)
    }

    @Test func aRefusedFolderCopiesTheNoteAsItIs() async throws {
        let vault = try TempFolder()
        try vault.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("N.md", "![](p.png)\n")
        try outside.write("p.png", "PNG")
        let (session, card) = try await session(for: vault, showing: outside.url.appendingPathComponent("N.md"))
        let folder = outside.url
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        NoteLinkOpener.shared.folderAccessRequest = { _ in nil }
        defer { NoteLinkOpener.shared.folderAccessRequest = nil }

        let path = try await session.copyExternalFile(card, intoFolder: "").get()
        #expect(try withoutNewID(text(vault, path)) == "![](p.png)\n")
        #expect(attachments(in: vault).isEmpty)
    }
}
