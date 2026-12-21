import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The whole way of a file that Finder opens, from the event to the card of the window (issue #1022): cold start
/// (the file comes before any window or vault), warm start (a window works), and the vault of the window being
/// opened again while the card is shown (the app gives the vault the server's ID, #1019).
@MainActor
@Suite(.serialized) struct ExternalOpenPipelineTests {
    private func makeModel(
        store: InMemoryVaultStore = InMemoryVaultStore(), bookmarks: FakeBookmarks = FakeBookmarks(),
        workspace: MemoryWorkspaceStore = MemoryWorkspaceStore()
    ) -> AppModel {
        AppModel(
            store: store, bookmarks: bookmarks.service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1), workspaceStore: workspace)
    }

    /// Opens the vault of `model` again the way the adoption of the server's vault ID does (#1019): a new opening
    /// of the same folder replaces the session.
    private func reopen(_ model: AppModel, folder: URL) async throws {
        let recent = try #require(model.recents.first)
        let token = model.beginOpening()
        await model.open(
            scope: SecurityScope(url: folder), name: recent.name, bookmark: recent.bookmark, welcome: false,
            token: token)
    }

    /// Waits for `condition` by yielding, not sleeping: the test acts in the very moment it holds (a session that is
    /// published but still starting), which a sleeping poll would miss.
    private func soon(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    // MARK: Reproductions (fail without the fix)

    /// At a cold start the system can hand the file over before `applicationDidFinishLaunching`, where the host
    /// sets `needsWindow`: the request for a window went to the empty default and nobody asked again.
    @Test func aFileThatCameBeforeTheHostCouldOpenAWindowAsksOnceItCan() throws {
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let opener = NoteLinkOpener()

        opener.handle([outside.url.appendingPathComponent("Loose.md")])
        var asked = 0
        opener.needsWindow = { asked += 1 }

        #expect(asked == 1)
        #expect(opener.fileQueue.count == 1)
    }

    /// The card lives in the session: when the vault of the window opens again (the adoption of the server's ID
    /// does that a moment after the start), the new session must show it again instead of dropping it silently.
    @Test func theCardSurvivesTheVaultOfTheWindowOpeningAgain() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let opener = NoteLinkOpener()
        opener.register(model)
        #expect(await opener.openFile(outside.url.appendingPathComponent("Loose.md")) == nil)
        let first = try #require(model.session)
        #expect(first.externalFile?.name == "Loose.md")

        try await reopen(model, folder: folder.url)

        let second = try #require(model.session)
        #expect(second !== first)
        #expect(second.externalFile?.name == "Loose.md")
        #expect(second.externalFile?.text == "# Loose\n")
        #expect(model.fileFailure == nil)
    }

    /// The tabs of the vault come back under the card; closing the card shows the note of the active tab.
    @Test func theRestoredTabsAreUnderTheCarriedCard() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        try folder.write("b.md", "# B\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        model.session?.open("a.md")
        model.session?.open("b.md", inNewTab: true)
        #expect(await eventually { model.session?.openNote?.path == "b.md" })
        await model.session?.showExternalFile(outside.url.appendingPathComponent("Loose.md"))

        try await reopen(model, folder: folder.url)

        let session = try #require(model.session)
        #expect(session.externalFile?.name == "Loose.md")
        #expect(session.tabs.count == 2)
        session.closeExternalFile()
        #expect(await eventually { session.openNote?.path == "b.md" })
    }

    // MARK: What the carrying of the card must not do

    /// What arrives while the vault opens again is newer than the carried card and stays (Codex on #1034).
    @Test func aFileDeliveredWhileTheVaultOpensAgainIsNotReplacedByTheCarriedCard() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        try outside.write("Newer.md", "# Newer\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let opener = NoteLinkOpener()
        opener.register(model)
        await opener.openFile(outside.url.appendingPathComponent("Loose.md"))
        let first = try #require(model.session)

        let reopening = Task { try await reopen(model, folder: folder.url) }
        // The new session is published before it starts; the file arrives while it starts.
        #expect(await soon { model.session != nil && model.session !== first })
        await opener.openFile(outside.url.appendingPathComponent("Newer.md"))
        try await reopening.value

        #expect(model.session?.externalFile?.name == "Newer.md")
    }

    @Test func aNoteOpenedWhileTheVaultOpensAgainIsNotCoveredByTheCarriedCard() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        try folder.write("b.md", "# B\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        await model.session?.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        let first = try #require(model.session)

        let reopening = Task { try await reopen(model, folder: folder.url) }
        #expect(await soon { model.session != nil && model.session !== first })
        let second = try #require(model.session)
        // After the start restored the tabs, before it ends (indexing, sync): what the user clicks.
        #expect(await soon { second.workspaceReady })
        second.open("b.md")
        try await reopening.value

        #expect(second.externalFile == nil)
        #expect(await eventually { second.openNote?.path == "b.md" })
    }

    @Test func aCardTheUserClosedDoesNotComeBackWithTheVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        session.closeExternalFile()

        try await reopen(model, folder: folder.url)

        #expect(model.session?.externalFile == nil)
    }

    @Test func theCardDoesNotFollowIntoAnotherVault() async throws {
        let first = try TempFolder()
        try first.write("a.md", "# A\n")
        let second = try TempFolder()
        try second.write("b.md", "# B\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: first.url)
        await model.session?.showExternalFile(outside.url.appendingPathComponent("Loose.md"))

        await model.open(folder: second.url)
        #expect(model.session?.externalFile == nil)
        // Nor does it wait for the first vault to come back.
        await model.open(folder: first.url)
        #expect(model.session?.externalFile == nil)
    }

    @Test func aFileThatDisappearedBeforeTheVaultOpenedAgainIsReported() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        await model.session?.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        try FileManager.default.removeItem(at: outside.url.appendingPathComponent("Loose.md"))

        try await reopen(model, folder: folder.url)

        #expect(model.session?.externalFile == nil)
        #expect(model.fileFailure == .unreadable(name: "Loose.md"))
    }

    // MARK: Regression guard of the whole way

    /// Cold start: the file waits in the queue before any window, the window restores the last vault (with its
    /// tabs and the home page), registers, gets the card and keeps it.
    @Test(arguments: [HomePage.none, .note("Home.md"), .dailyNote])
    func coldStartQueuesTheFileUntilTheWindowHasRestoredItsVault(home: HomePage) async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        try folder.write("b.md", "# B\n")
        try folder.write("Home.md", "# Home\n")
        try Vault.open(at: folder.url).setHomePage(home)
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let workspace = MemoryWorkspaceStore()
        // An earlier run: the vault is remembered with two tabs.
        let earlier = makeModel(store: store, bookmarks: bookmarks, workspace: workspace)
        await earlier.open(folder: folder.url)
        earlier.session?.open("a.md")
        earlier.session?.open("b.md", inNewTab: true)
        #expect(await eventually { earlier.session?.openNote?.path == "b.md" })
        earlier.shutdown()

        let opener = NoteLinkOpener()
        var asked = 0
        opener.handle([outside.url.appendingPathComponent("Loose.md")])
        opener.needsWindow = { asked += 1 }
        #expect(opener.fileQueue.count == 1)
        let model = makeModel(store: store, bookmarks: bookmarks, workspace: workspace)
        await model.restoreLastVault()
        opener.register(model)

        let session = try #require(model.session)
        #expect(await eventually { opener.fileQueue.isEmpty && session.externalFile?.name == "Loose.md" })
        // Nothing that the start left running takes it away.
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.externalFile?.name == "Loose.md")
        #expect(session.tabs.count >= 2)  // the restored tabs (and the home page, when it has one)
        #expect(asked == 1)
    }

    /// Warm start: the file goes to the window the user works in (the last active one with a vault), through the
    /// same queue as at a cold start.
    @Test func warmStartDeliversToTheWindowTheUserWorksIn() async throws {
        let first = try TempFolder()
        try first.write("a.md", "# A\n")
        let second = try TempFolder()
        try second.write("b.md", "# B\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let one = makeModel()
        await one.open(folder: first.url)
        let two = makeModel()
        await two.open(folder: second.url)
        let opener = NoteLinkOpener()
        opener.register(one)
        opener.register(two)
        opener.markActive(two)
        var asked = 0
        opener.needsWindow = { asked += 1 }

        opener.handle([outside.url.appendingPathComponent("Loose.md")])

        #expect(await eventually { two.session?.externalFile?.name == "Loose.md" })
        #expect(one.session?.externalFile == nil)
        #expect(opener.fileQueue.isEmpty)
        #expect(asked == 0)
    }

    /// A file that cannot be shown is never dropped silently: the window gets the alert.
    @Test func aFileThatIsNotTextGivesTheWindowAnAlert() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        let file = outside.url.appendingPathComponent("Binary.md")
        try Data([0xFF, 0xFE, 0x00, 0xD8, 0xC3]).write(to: file)
        let model = makeModel()
        await model.open(folder: folder.url)
        let opener = NoteLinkOpener()
        opener.register(model)

        opener.handle([file])

        #expect(await eventually { model.fileFailure == .notText(name: "Binary.md") })
        #expect(model.session?.externalFile == nil)
    }
}
