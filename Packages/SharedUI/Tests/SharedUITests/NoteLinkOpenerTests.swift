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
            watcherBackend: .polling(interval: 0.1), indexLocation: .directory(indexFolder.url))
    }

    /// The index of every vault the tests open.
    private let indexFolder: TempFolder

    init() throws {
        indexFolder = try TempFolder()
    }

    private func url(_ id: UUID, _ noteID: String) -> URL {
        URL(string: NoteLink(vaultID: id, noteID: noteID)?.urlString ?? "note62://open")!
    }

    /// The frontmatter with the stable ID of a note.
    private func note(_ id: String) -> String {
        "---\nid: \(id)\n---\n"
    }

    @Test func opensTheNoteInTheOpenVault() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Plan.md", note("plan") + "# Plan\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.id, "plan"))
        #expect(failure == nil)
        #expect(session.selection == "Projects/Plan.md")
        #expect(await eventually { session.openNote?.path == "Projects/Plan.md" })
        #expect(model.linkFailure == nil)
    }

    /// The window shows the vault while it is still being read: the link waits for it.
    @Test func aLinkThatComesWhileTheVaultIsStillReadWaitsForIt() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Plan.md", note("plan") + "# Plan\n")
        let model = makeModel()
        let opening = Task { await model.open(folder: folder.url) }
        while model.session == nil { await Task.yield() }
        let session = try #require(model.session)
        #expect(session.isLoading)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.id, "plan"))
        #expect(failure == nil)
        #expect(model.linkFailure == nil)
        #expect(await eventually { session.openNote?.path == "Projects/Plan.md" })
        await opening.value
        #expect(session.openNote?.path == "Projects/Plan.md")
    }

    /// The window closes the vault before it is read: the link ends instead of waiting for ever.
    @Test func aLinkEndsWhenTheVaultClosesBeforeItIsRead() async throws {
        let folder = try TempFolder()
        try folder.write("Plan.md", note("plan") + "# Plan\n")
        let model = makeModel()
        let opening = Task { await model.open(folder: folder.url) }
        while model.session == nil { await Task.yield() }
        let session = try #require(model.session)
        #expect(session.isLoading)
        let waiting = Task { await session.waitForStart() }
        await Task.yield()
        session.stop()
        await waiting.value
        await opening.value
        #expect(session.isStopped)
    }

    @Test func idFindsTheOpenVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", note("a") + "# A\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.id, "a"))
        #expect(failure == nil)
        #expect(session.selection == "a.md")
        // The ID in capitals is the same ID.
        let upper = URL(string: "note62://open?vault=\(session.vault.id.uuidString)&note=a")!
        #expect(await opener.open(url: upper) == nil)
    }

    @Test func idFindsARememberedVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", note("a") + "# A\n")
        let (store, bookmarks) = (InMemoryVaultStore(), FakeBookmarks())
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        let id = try #require(model.session?.vault.id)
        model.closeVault()

        let opener = NoteLinkOpener()
        opener.register(model)
        #expect(await opener.open(url: url(id, "a")) == nil)
        #expect(model.session?.vault.id == id)
        #expect(model.session?.selection == "a.md")
    }

    /// The vault ID decides, not which vault has a note with the note ID.
    @Test func aKnownIDOpensItsVaultWhenAnotherOpenVaultHoldsTheNoteToo() async throws {
        let first = try TempFolder()
        let second = try TempFolder()
        try first.write("a.md", note("a") + "# First\n")
        try second.write("a.md", note("a") + "# Second\n")
        let model = makeModel()
        await model.open(folder: first.url)
        let firstID = try #require(model.session?.vault.id)
        await model.open(folder: second.url)
        #expect(model.session?.vault.id != firstID)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: url(firstID, "a")) == nil)
        #expect(model.session?.vault.id == firstID)
    }

    /// The vault ID is the only way a link finds its vault (#1026): an ID no vault here has opens nothing, even when
    /// an open vault and a remembered one have a note with the ID of the link.
    @Test func anUnknownIDOpensNothingAndSaysTheVaultIsNotKnown() async throws {
        let remembered = try TempFolder()
        let current = try TempFolder()
        try remembered.write("Inbox/a.md", note("a") + "# A\n")
        try current.write("Inbox/a.md", note("a") + "# A\n")
        let model = makeModel()
        await model.open(folder: remembered.url)
        await model.open(folder: current.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(UUID(), "a"))
        #expect(failure == .vaultNotKnownYet)
        #expect(model.linkFailure == failure)
        #expect(model.session === session && session.openNote == nil)
        // The alert names no vault: the link may mean none of them.
        #expect(!NoteLinkFailureText.message(.vaultNotKnownYet).contains(session.vault.name))
    }

    @Test func missingNoteShowsAMessage() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", note("a"))
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.open(url: url(session.vault.id, "missing"))
        #expect(failure == .noteNotFound(vault: session.vault.name, noteID: "missing"))
        #expect(model.linkFailure == failure)
        #expect(session.openNote == nil)
    }

    /// The note is found by its `id` only (#1030): a link whose ID is the path or the title of a note without
    /// that ID opens nothing.
    @Test func aPathOrATitleIsNoID() async throws {
        let folder = try TempFolder()
        try folder.write("Plan.md", "# Plan\n")
        try folder.write("Other.md", "---\ntitle: Plan\n---\n# Other\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        for id in ["Plan.md", "Plan", "Other.md"] {
            let failure = await opener.open(url: url(session.vault.id, id))
            #expect(failure == .noteNotFound(vault: session.vault.name, noteID: id), "\(id)")
        }
        #expect(session.openNote == nil)
    }

    /// The link of a note keeps working after the note is renamed and moved to another folder.
    @Test func theLinkFollowsARenameAndAMove() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Draft.md", note("plan-1") + "# Plan\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)
        let link = url(session.vault.id, "plan-1")

        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("Inbox/Draft.md"),
            to: folder.url.appendingPathComponent("Projects/Plan.md"))
        #expect(
            await eventuallyQuery {
                (try? await session.index?.note(stableID: "plan-1"))?.path == "Projects/Plan.md"
            })
        #expect(await eventually { session.root.item(at: "Projects/Plan.md") != nil })

        #expect(await opener.open(url: link) == nil)
        #expect(session.selection == "Projects/Plan.md")
    }

    /// Notes that share an ID (a copied file): the one whose path sorts first opens.
    @Test func ofNotesThatShareTheIDTheFirstPathOpens() async throws {
        let folder = try TempFolder()
        try folder.write("b.md", note("same"))
        try folder.write("a/z.md", note("same"))
        try folder.write("c/a.md", note("same"))
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        #expect(await opener.open(url: url(session.vault.id, "same")) == nil)
        #expect(session.selection == "a/z.md")
    }

    @Test func invalidLinkShowsAMessage() async throws {
        let model = makeModel()
        let opener = NoteLinkOpener()
        opener.register(model)
        let failure = await opener.open(url: URL(string: "note62://open?id=\(UUID().uuidString)&path=x.md")!)
        #expect(failure == .invalidLink)
        #expect(model.linkFailure == .invalidLink)
        // The old form with a path is not valid (#1030), nor is a link without the vault ID (#1026).
        #expect(await opener.open(url: URL(string: "note62://open?vault=V&note=a")!) == .invalidLink)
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
