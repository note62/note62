import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct NoteLinkOpenerTests {
    private func makeModel(
        store: InMemoryVaultStore = InMemoryVaultStore(), bookmarks: FakeBookmarks = FakeBookmarks()
    ) -> AppModel {
        AppModel(
            store: store, bookmarks: bookmarks.service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1))
    }

    private func url(_ vault: String, _ path: String) -> URL {
        URL(string: NoteLink(vault: vault, path: path)?.urlString ?? "note62://open")!
    }

    @Test func opensTheNoteInTheOpenVault() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Plan.md", "# Plan\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.name, "Projects/Plan.md"))
        #expect(failure == nil)
        #expect(session.selection == "Projects/Plan.md")
        #expect(await eventually { session.openNote?.path == "Projects/Plan.md" })
        #expect(model.linkFailure == nil)
    }

    @Test func opensTheVaultFromTheRememberedOnes() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let (store, bookmarks) = (InMemoryVaultStore(), FakeBookmarks())
        let first = makeModel(store: store, bookmarks: bookmarks)
        await first.open(folder: folder.url)
        let name = try #require(first.session?.vault.name)
        first.closeVault()
        #expect(first.session == nil)

        let opener = NoteLinkOpener()
        opener.register(first)
        let failure = await opener.open(url: url(name.uppercased(), "a.md"))
        #expect(failure == nil)
        let session = try #require(first.session)
        #expect(session.selection == "a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
    }

    @Test func unknownVaultShowsAMessageAndOpensNothing() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url("No such vault", "a.md"))
        #expect(failure == .unknownVault("No such vault"))
        #expect(model.linkFailure == failure)
        #expect(model.session?.openNote == nil)
    }

    @Test func missingNoteShowsAMessage() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.name, "missing.md"))
        #expect(failure == .noteNotFound(vault: session.vault.name, path: "missing.md"))
        #expect(model.linkFailure == failure)
        #expect(session.openNote == nil)
    }

    @Test func aFolderAndASymbolicLinkAreNotOpened() async throws {
        let folder = try TempFolder()
        try folder.write("dir/a.md")
        let outside = try TempFolder()
        try outside.write("secret.md", "secret\n")
        try FileManager.default.createSymbolicLink(
            at: folder.url.appendingPathComponent("link.md"),
            withDestinationURL: outside.url.appendingPathComponent("secret.md"))
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        for path in ["dir", "link.md"] {
            let failure = await opener.open(url: url(session.vault.name, path))
            #expect(failure == .noteNotFound(vault: session.vault.name, path: path), "\(path)")
        }
        #expect(session.openNote == nil)
    }

    @Test func invalidLinkShowsAMessage() async throws {
        let model = makeModel()
        let opener = NoteLinkOpener()
        opener.register(model)
        let failure = await opener.open(url: URL(string: "note62://open?vault=V&path=../x.md")!)
        #expect(failure == .invalidLink)
        #expect(model.linkFailure == .invalidLink)
    }

    @Test func otherHostsOfTheSchemeAreIgnored() async throws {
        let model = makeModel()
        let opener = NoteLinkOpener()
        opener.register(model)
        opener.handle([URL(string: "note62://app/index.html")!, URL(string: "note62://vault/a.md")!])
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.linkFailure == nil)
    }
}
