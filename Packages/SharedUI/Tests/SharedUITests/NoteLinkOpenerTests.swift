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

    /// A link by ID; with a name too, the older form with `&vault=` that links written before #1026 have.
    private func idURL(_ id: UUID?, name: String?, _ path: String) -> URL {
        var text = NoteLink(vaultID: id, vault: name, path: path)?.urlString ?? "note62://open"
        if id != nil, let name, let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            text += "&vault=\(encoded)"
        }
        return URL(string: text)!
    }

    @Test func idFindsTheOpenVaultWhateverItsNameIs() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: idURL(session.vault.id, name: "second-brain", "a.md"))
        #expect(failure == nil)
        #expect(session.selection == "a.md")
        // The ID in capitals is the same ID.
        let upper = URL(string: "note62://open?id=\(session.vault.id.uuidString)&path=a.md")!
        #expect(await opener.open(url: upper) == nil)
    }

    @Test func idFindsARememberedVaultWhateverItsName() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let (store, bookmarks) = (InMemoryVaultStore(), FakeBookmarks())
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        let id = try #require(model.session?.vault.id)
        model.closeVault()

        let opener = NoteLinkOpener()
        opener.register(model)
        #expect(await opener.open(url: idURL(id, name: "another name", "a.md")) == nil)
        #expect(model.session?.vault.id == id)
        #expect(model.session?.selection == "a.md")
    }

    @Test func idWinsOverANameThatBelongsToAnotherVault() async throws {
        let first = try TempFolder()
        let second = try TempFolder()
        try first.write("a.md", "# First\n")
        try second.write("a.md", "# Second\n")
        let model = makeModel()
        await model.open(folder: first.url)
        let firstID = try #require(model.session?.vault.id)
        await model.open(folder: second.url)
        let secondName = try #require(model.session?.vault.name)
        #expect(model.session?.vault.id != firstID)
        let opener = NoteLinkOpener()
        opener.register(model)

        // The name points to the open second vault, the ID to the remembered first one: the ID wins.
        #expect(await opener.open(url: idURL(firstID, name: secondName, "a.md")) == nil)
        #expect(model.session?.vault.id == firstID)
    }

    @Test func anUnknownIDFallsBackToTheName() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: idURL(UUID(), name: session.vault.name, "a.md")) == nil)
        #expect(session.selection == "a.md")
        #expect(model.linkFailure == nil)
    }

    /// A vault that has not taken the shared ID yet (#1026): the one vault that holds the note opens it.
    @Test func anUnknownIDOpensTheOnlyOpenVaultThatHoldsTheNote() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: idURL(UUID(), name: nil, "Inbox/a.md")) == nil)
        #expect(session.selection == "Inbox/a.md")
        #expect(model.linkFailure == nil)
    }

    @Test func anUnknownIDOpensTheOnlyRememberedVaultThatHoldsTheNote() async throws {
        let first = try TempFolder()
        let second = try TempFolder()
        try first.write("Inbox/a.md", "# A\n")
        try second.write("b.md", "# B\n")
        let model = makeModel()
        await model.open(folder: first.url)
        let firstID = try #require(model.session?.vault.id)
        await model.open(folder: second.url)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: idURL(UUID(), name: nil, "Inbox/a.md")) == nil)
        #expect(model.session?.vault.id == firstID)
        #expect(model.session?.selection == "Inbox/a.md")
    }

    @Test func anUnknownIDSaysTheVaultIsNotKnownYetWhenTwoVaultsHoldTheNote() async throws {
        let first = try TempFolder()
        let second = try TempFolder()
        try first.write("a.md", "# A\n")
        try second.write("a.md", "# A too\n")
        let model = makeModel()
        await model.open(folder: first.url)
        await model.open(folder: second.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: idURL(UUID(), name: nil, "a.md"))
        #expect(failure == .vaultNotKnownYet)
        #expect(model.linkFailure == failure)
        #expect(model.session === session && session.openNote == nil)
        // The alert names no vault: the link may mean none of them.
        let message = NoteLinkFailureText.message(.vaultNotKnownYet)
        #expect(!message.contains(session.vault.name))
    }

    /// A hidden file or an attachment the editor does not open is no note the link can open: a remembered vault
    /// that alone has it does not replace the vault of the window.
    @Test func anUnknownIDDoesNotSwitchToAVaultWhoseFileTheEditorDoesNotOpen() async throws {
        let remembered = try TempFolder()
        let current = try TempFolder()
        try remembered.write(".draft.md", "# Draft\n")
        try remembered.write("Images/photo.png", "png")
        try current.write("b.md", "# B\n")
        let model = makeModel()
        await model.open(folder: remembered.url)
        await model.open(folder: current.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        for path in [".draft.md", "Images/photo.png"] {
            let failure = await opener.open(url: idURL(UUID(), name: nil, path))
            #expect(failure == .vaultNotKnownYet, "\(path)")
            #expect(model.session === session && session.openNote == nil, "\(path)")
        }
    }

    /// A remembered vault whose ignore rules hide the note does not hold it (its tree does not show it).
    @Test func anUnknownIDIgnoresANoteThatARememberedVaultIgnores() async throws {
        let ignoring = try TempFolder()
        let other = try TempFolder()
        try ignoring.write("Private/a.md", "# Hidden\n")
        try ignoring.write(".note62/settings.json", #"{"ignore": ["Private/"]}"#)
        try other.write("Private/a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: ignoring.url)
        await model.open(folder: other.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: idURL(UUID(), name: nil, "Private/a.md")) == nil)
        #expect(model.session === session && session.selection == "Private/a.md")
    }

    /// The window swaps its vault while the remembered vaults are looked up: what it holds afterwards counts, so a
    /// note of the vault it opened meanwhile is not taken for the one of the link.
    @Test func aWindowThatSwapsItsVaultDuringTheLookupIsLookedAtAgain() async throws {
        let first = try TempFolder()
        let swapped = try TempFolder()
        try first.write("a.md", "# First\n")
        try swapped.write("a.md", "# Swapped\n")
        let model = makeModel()
        await model.open(folder: first.url)
        let opener = NoteLinkOpener()
        opener.register(model)
        opener.pathLookupDidFinish = { @MainActor in
            await model.open(folder: swapped.url)
        }

        let failure = await opener.open(url: idURL(UUID(), name: nil, "a.md"))
        #expect(failure == .vaultNotKnownYet)
        #expect(model.session?.openNote == nil)
    }

    /// A remembered vault on a volume that ignores letter case finds `A.md` for `a.md`; its tree would not, so it
    /// does not count.
    @Test func anUnknownIDCountsOnlyTheSpellingTheTreeMatches() async throws {
        let other = try TempFolder()
        let open = try TempFolder()
        try other.write("Inbox/A.md", "# Other\n")
        try open.write("Inbox/a.md", "# A\n")
        let model = makeModel()
        await model.open(folder: other.url)
        await model.open(folder: open.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: idURL(UUID(), name: nil, "Inbox/a.md")) == nil)
        #expect(model.session === session && session.selection == "Inbox/a.md")
    }

    /// Two windows with the vault that holds the note: the one the user works in opens it.
    @Test func anUnknownIDOpensTheNoteInTheActiveWindowOfTheVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let (store, bookmarks) = (InMemoryVaultStore(), FakeBookmarks())
        let first = makeModel(store: store, bookmarks: bookmarks)
        let second = makeModel(store: store, bookmarks: bookmarks)
        await first.open(folder: folder.url)
        await second.open(folder: folder.url)
        let firstSession = try #require(first.session)
        let secondSession = try #require(second.session)
        let opener = NoteLinkOpener()
        opener.register(first)
        opener.register(second)
        opener.markActive(second)

        #expect(await opener.open(url: idURL(UUID(), name: nil, "a.md")) == nil)
        #expect(secondSession.selection == "a.md")
        #expect(firstSession.selection != "a.md")
    }

    @Test func anUnknownIDWithoutTheNoteAnywhereSaysTheVaultIsNotKnownYet() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: idURL(UUID(), name: nil, "Elsewhere/b.md"))
        #expect(failure == .vaultNotKnownYet)
        #expect(model.session?.openNote == nil)
    }

    /// A link written before #1026 names its vault by name too: an unknown ID with an unknown name keeps the alert
    /// that names it.
    @Test func anOlderLinkWithAnUnknownIDAndNameNamesTheVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: idURL(UUID(), name: "Elsewhere", "b.md"))
        #expect(failure == .unknownVault("Elsewhere"))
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
