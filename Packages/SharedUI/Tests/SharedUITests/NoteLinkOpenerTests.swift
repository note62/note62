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

    private func url(_ id: UUID, _ path: String) -> URL {
        URL(string: NoteLink(vaultID: id, path: path)?.urlString ?? "note62://open")!
    }

    @Test func opensTheNoteInTheOpenVault() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Plan.md", "# Plan\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.id, "Projects/Plan.md"))
        #expect(failure == nil)
        #expect(session.selection == "Projects/Plan.md")
        #expect(await eventually { session.openNote?.path == "Projects/Plan.md" })
        #expect(model.linkFailure == nil)
    }

    @Test func idFindsTheOpenVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.id, "a.md"))
        #expect(failure == nil)
        #expect(session.selection == "a.md")
        // The ID in capitals is the same ID.
        let upper = URL(string: "note62://open?id=\(session.vault.id.uuidString)&path=a.md")!
        #expect(await opener.open(url: upper) == nil)
    }

    @Test func idFindsARememberedVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let (store, bookmarks) = (InMemoryVaultStore(), FakeBookmarks())
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        let id = try #require(model.session?.vault.id)
        model.closeVault()

        let opener = NoteLinkOpener()
        opener.register(model)
        #expect(await opener.open(url: url(id, "a.md")) == nil)
        #expect(model.session?.vault.id == id)
        #expect(model.session?.selection == "a.md")
    }

    /// The ID decides, not which vault has a note at the path.
    @Test func aKnownIDOpensItsVaultWhenAnotherOpenVaultHoldsTheNoteToo() async throws {
        let first = try TempFolder()
        let second = try TempFolder()
        try first.write("a.md", "# First\n")
        try second.write("a.md", "# Second\n")
        let model = makeModel()
        await model.open(folder: first.url)
        let firstID = try #require(model.session?.vault.id)
        await model.open(folder: second.url)
        #expect(model.session?.vault.id != firstID)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: url(firstID, "a.md")) == nil)
        #expect(model.session?.vault.id == firstID)
    }

    /// The vault ID is the only way a link finds its vault (#1026): an ID no vault here has opens nothing, even when
    /// an open vault and a remembered one have a note at the path of the link.
    @Test func anUnknownIDOpensNothingAndSaysTheVaultIsNotKnown() async throws {
        let remembered = try TempFolder()
        let current = try TempFolder()
        try remembered.write("Inbox/a.md", "# A\n")
        try current.write("Inbox/a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: remembered.url)
        await model.open(folder: current.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(UUID(), "Inbox/a.md"))
        #expect(failure == .vaultNotKnownYet)
        #expect(model.linkFailure == failure)
        #expect(model.session === session && session.openNote == nil)
        // The alert names no vault: the link may mean none of them.
        #expect(!NoteLinkFailureText.message(.vaultNotKnownYet).contains(session.vault.name))
    }

    @Test func missingNoteShowsAMessage() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.id, "missing.md"))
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
            let failure = await opener.open(url: url(session.vault.id, path))
            #expect(failure == .noteNotFound(vault: session.vault.name, path: path), "\(path)")
        }
        #expect(session.openNote == nil)
    }

    @Test func invalidLinkShowsAMessage() async throws {
        let model = makeModel()
        let opener = NoteLinkOpener()
        opener.register(model)
        let failure = await opener.open(url: URL(string: "note62://open?id=\(UUID().uuidString)&path=../x.md")!)
        #expect(failure == .invalidLink)
        #expect(model.linkFailure == .invalidLink)
        // A link without the vault ID is not valid (#1026), whatever vault its name means.
        #expect(await opener.open(url: URL(string: "note62://open?vault=V&path=a.md")!) == .invalidLink)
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
