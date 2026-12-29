import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Bookmark service that stores the path as "bookmark data" and can report a bookmark as stale or broken.
final class FakeBookmarks: @unchecked Sendable {
    private let lock = NSLock()
    private var _stale = false
    private var _broken = false
    private var _made = 0

    var stale: Bool {
        get { lock.withLock { _stale } }
        set { lock.withLock { _stale = newValue } }
    }
    var broken: Bool {
        get { lock.withLock { _broken } }
        set { lock.withLock { _broken = newValue } }
    }
    var made: Int { lock.withLock { _made } }

    var service: BookmarkService {
        BookmarkService(
            make: { [self] url in
                let number = lock.withLock { () -> Int in
                    _made += 1
                    return _made
                }
                return Data("bookmark\(number):\(url.path)".utf8)
            },
            resolve: { [self] data in
                if broken { throw CocoaError(.fileReadCorruptFile) }
                let text = String(bytes: data, encoding: .utf8) ?? ""
                let path = String(text.drop { $0 != ":" }.dropFirst())
                return (URL(fileURLWithPath: path, isDirectory: true), stale)
            }
        )
    }
}

@MainActor
@Suite struct AppModelTests {
    private let welcome = WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n")

    private func makeModel(
        store: InMemoryVaultStore = InMemoryVaultStore(), bookmarks: FakeBookmarks = FakeBookmarks()
    ) -> AppModel {
        AppModel(
            store: store, bookmarks: bookmarks.service, welcomeNote: { [welcome] in welcome },
            watcherBackend: .polling(interval: 0.1))
    }

    @Test func startsOnWelcomeScreenWithoutLastVault() async {
        let model = makeModel()
        await model.restoreLastVault()
        #expect(model.session == nil)
        #expect(model.failure == nil)
    }

    @Test func openingFolderRemembersItAndRestoresIt() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()

        let first = makeModel(store: store, bookmarks: bookmarks)
        await first.open(folder: folder.url)
        let session = try #require(first.session)
        #expect(session.root.item(at: "a.md") != nil)
        #expect(store.recents.count == 1)
        #expect(store.lastVaultID == session.vault.id)
        #expect(store.recents.first?.name == folder.url.lastPathComponent)
        first.shutdown()

        // A new window restores the last vault from the stored bookmark.
        let second = makeModel(store: store, bookmarks: bookmarks)
        await second.restoreLastVault()
        let restored = try #require(second.session)
        #expect(restored.vault.id == session.vault.id)
        #expect(restored.root.item(at: "a.md") != nil)
        second.shutdown()
    }

    @Test func staleBookmarkIsRefreshed() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        model.closeVault()
        #expect(bookmarks.made == 1)
        let before = try #require(store.recents.first).bookmark

        bookmarks.stale = true
        await model.open(recent: try #require(model.recents.first))
        #expect(model.session != nil)
        #expect(bookmarks.made == 2)
        let after = try #require(store.recents.first).bookmark
        #expect(after != before)
        #expect(String(bytes: after, encoding: .utf8)?.hasPrefix("bookmark2:") == true)
        model.shutdown()
    }

    @Test func unresolvableBookmarkShowsFailureAndKeepsEntry() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        model.shutdown()

        let again = makeModel(store: store, bookmarks: bookmarks)
        bookmarks.broken = true
        await again.restoreLastVault()
        #expect(again.session == nil)
        #expect(again.failure == .bookmarkUnresolvable(name: folder.url.lastPathComponent))
        #expect(again.recents.count == 1)
    }

    @Test func missingFolderShowsFailure() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let model = makeModel(store: store)
        await model.open(folder: folder.url)
        model.closeVault()
        try FileManager.default.removeItem(at: folder.url)
        await model.open(recent: try #require(model.recents.first))
        #expect(model.session == nil)
        #expect(model.failure == .folderMissing(name: folder.url.lastPathComponent))
    }

    @Test func newerFormatShowsFailure() async throws {
        let folder = try TempFolder()
        try folder.write(
            ".note62/vault.json",
            "{\"vaultID\":\"\(UUID().uuidString)\",\"formatVersion\":99,\"name\":\"Future\"}")
        let model = makeModel()
        await model.open(folder: folder.url)
        #expect(model.session == nil)
        #expect(model.failure == .newerFormat(name: folder.url.lastPathComponent))
    }

    @Test func newVaultGetsWelcomeNoteAndItIsOpened() async throws {
        let folder = try TempFolder()
        let model = makeModel()
        await model.open(folder: folder.url, createWelcomeNote: true)
        let session = try #require(model.session)
        #expect(folder.exists("Welcome.md"))
        #expect(session.selection == "Welcome.md")
        #expect(await eventually { session.note == .loaded(path: "Welcome.md", text: "# Welcome\n") })
        model.shutdown()
    }

    @Test func theWelcomeNoteIsRecordedAsAStarterFile() async throws {
        let folder = try TempFolder()
        let model = makeModel()
        await model.open(folder: folder.url, createWelcomeNote: true)
        let session = try #require(model.session)
        let written = try Data(contentsOf: folder.url.appendingPathComponent("Welcome.md"))
        #expect(
            session.vault.starterFiles() == [
                StarterFile(path: "Welcome.md", sha256: ContentHash.sha256Hex(written))
            ])
        model.shutdown()
    }

    @Test func aFolderWithNotesRecordsNoStarterFile() async throws {
        let folder = try TempFolder()
        try folder.write("mine.md")
        let model = makeModel()
        await model.open(folder: folder.url, createWelcomeNote: true)
        #expect(model.session?.vault.starterFiles().isEmpty == true)
        model.shutdown()
    }

    @Test func existingNotesPreventWelcomeNote() async throws {
        let folder = try TempFolder()
        try folder.write("mine.md")
        let model = makeModel()
        await model.open(folder: folder.url, createWelcomeNote: true)
        #expect(!folder.exists("Welcome.md"))
        #expect(model.session?.selection == nil)
        model.shutdown()
    }

    @Test func openingExistingFolderDoesNotWriteWelcomeNote() async throws {
        let folder = try TempFolder()
        let model = makeModel()
        await model.open(folder: folder.url)
        #expect(!folder.exists("Welcome.md"))
        model.shutdown()
    }

    @Test func recentsAreOrderedAndDeduplicatedByVaultID() async throws {
        let one = try TempFolder()
        let two = try TempFolder()
        let store = InMemoryVaultStore()
        var clock = Date(timeIntervalSince1970: 1000)
        let model = AppModel(
            store: store, bookmarks: FakeBookmarks().service, welcomeNote: { WelcomeNote(fileName: "w.md", text: "w") },
            watcherBackend: .polling(interval: 0.1), now: { clock })
        await model.open(folder: one.url)
        clock += 10
        await model.open(folder: two.url)
        clock += 10
        await model.open(folder: one.url)
        #expect(model.recents.map(\.name) == [one.url.lastPathComponent, two.url.lastPathComponent])
        #expect(store.recents.count == 2)
        model.shutdown()
    }

    @Test func switchingVaultStopsPreviousSession() async throws {
        let one = try TempFolder()
        let two = try TempFolder()
        let model = makeModel()
        await model.open(folder: one.url)
        let first = try #require(model.session)
        await model.open(folder: two.url)
        let second = try #require(model.session)
        #expect(first !== second)
        #expect(second.vault.name == two.url.lastPathComponent)
        model.shutdown()
    }

    @Test func closingVaultForgetsLastButKeepsRecent() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let model = makeModel(store: store)
        await model.open(folder: folder.url)
        model.closeVault()
        #expect(model.session == nil)
        #expect(store.lastVaultID == nil)
        #expect(store.recents.count == 1)
    }

    @Test func closingAVaultKeepsTheLastVaultOfAnotherWindow() async throws {
        let one = try TempFolder()
        let two = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let first = makeModel(store: store, bookmarks: bookmarks)
        await first.open(folder: one.url)
        let second = makeModel(store: store, bookmarks: bookmarks)
        await second.open(folder: two.url)
        let remembered = try #require(second.session).vault.id
        first.closeVault()
        #expect(store.lastVaultID == remembered)
        second.shutdown()
    }

    @Test func restoringTheLastVaultDoesNotReplaceAnOpeningVault() async throws {
        let folder = try TempFolder()
        let other = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let seed = makeModel(store: store, bookmarks: bookmarks)
        await seed.open(folder: folder.url)
        seed.shutdown()
        let model = makeModel(store: store, bookmarks: bookmarks)
        let opening = Task { await model.open(folder: other.url) }
        await Task.yield()
        await model.restoreLastVault()
        await opening.value
        #expect(model.session?.vault.name == other.url.lastPathComponent)
        model.shutdown()
    }

    /// Waits (without a clock) until the request to open has started and the model is waiting for the vault.
    private func openingStarted(_ model: AppModel) async {
        while true {
            if case .opening = model.phase { return }
            await Task.yield()
        }
    }

    @Test func shutdownDuringOpeningCreatesNoSession() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let model = makeModel(store: store)
        let opening = Task { await model.open(folder: folder.url) }
        await openingStarted(model)
        model.shutdown()
        await opening.value
        #expect(model.session == nil)
        if case .welcome = model.phase {} else { Issue.record("expected the welcome screen") }
    }

    @Test func closingVaultDuringOpeningCreatesNoSession() async throws {
        let folder = try TempFolder()
        let model = makeModel()
        let opening = Task { await model.open(folder: folder.url) }
        await openingStarted(model)
        model.closeVault()
        await opening.value
        #expect(model.session == nil)
        if case .welcome = model.phase {} else { Issue.record("expected the welcome screen") }
    }

    @Test func shutdownDuringRestoreCreatesNoSession() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let first = makeModel(store: store, bookmarks: bookmarks)
        await first.open(folder: folder.url)
        first.shutdown()
        let model = makeModel(store: store, bookmarks: bookmarks)
        let restoring = Task { await model.restoreLastVault() }
        await openingStarted(model)
        model.shutdown()
        await restoring.value
        #expect(model.session == nil)
        #expect(store.lastVaultID != nil)  // shutdown does not forget the last vault
    }

    @Test func forgetRemovesEntry() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let model = makeModel(store: store)
        await model.open(folder: folder.url)
        model.closeVault()
        model.forget(try #require(model.recents.first))
        #expect(model.recents.isEmpty)
        #expect(store.recents.isEmpty)
    }

    @Test func unrememberedOpenLeavesStoreUntouched() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let model = makeModel(store: store)
        await model.open(folder: folder.url, remember: false)
        #expect(model.session != nil)
        #expect(store.recents.isEmpty)
        #expect(store.lastVaultID == nil)
        model.shutdown()
    }

    @Test func existingWelcomeFileIsNeverOverwritten() async throws {
        let folder = try TempFolder()
        // The ignore rule hides every note from the scan, but the file exists.
        try folder.write(".note62/settings.json", "{\"ignore\": [\"*.md\"]}")
        try folder.write("Welcome.md", "my own text\n")
        let model = makeModel()
        await model.open(folder: folder.url, createWelcomeNote: true)
        #expect(model.session != nil)
        let text = try String(contentsOf: folder.url.appendingPathComponent("Welcome.md"), encoding: .utf8)
        #expect(text == "my own text\n")
        model.shutdown()
    }

    /// A big vault (with a welcome note, so it is scanned) takes longer to open than a small one.
    private func slowFolder() async throws -> TempFolder {
        let folder = try TempFolder()
        try await folder.writeMany(4000) { "Folder \($0 % 40)/Note \($0).md" }
        try folder.write(".note62/settings.json", "{\"ignore\": [\"*.md\"]}")
        return folder
    }

    @Test func slowerOlderOpenDoesNotOverrideNewerOne() async throws {
        let slow = try await slowFolder()
        let fast = try TempFolder()
        let model = makeModel()
        // The older open starts inline (token 1), the newer one is queued before any continuation of the older one
        // can be, so the order of the tokens does not depend on timing or on how busy the main actor is.
        let newer = Task { await model.open(folder: fast.url) }
        await model.open(folder: slow.url, createWelcomeNote: true)  // the older request must be ignored
        await newer.value
        #expect(model.session?.vault.name == fast.url.lastPathComponent)
        #expect(model.recents.map(\.name) == [fast.url.lastPathComponent])
        model.shutdown()
    }

    @Test func olderOpenSuccessDoesNotHideNewerFailure() async throws {
        let slow = try await slowFolder()
        let missing = try TempFolder()
        let model = makeModel()
        let newer = Task { await model.open(folder: missing.url.appendingPathComponent("nope")) }
        await model.open(folder: slow.url, createWelcomeNote: true)  // the older request must be ignored
        await newer.value
        #expect(model.session == nil)
        #expect(model.failure != nil)
        #expect(model.recents.isEmpty)
    }

    @Test func windowsShareTheListOfVaults() async throws {
        let one = try TempFolder()
        let two = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let windowA = makeModel(store: store, bookmarks: bookmarks)
        let windowB = makeModel(store: store, bookmarks: bookmarks)
        await windowA.open(folder: one.url)
        await windowB.open(folder: two.url)  // B loaded its list before A added a vault
        #expect(Set(store.recents.map(\.name)) == [one.url.lastPathComponent, two.url.lastPathComponent])
        #expect(windowB.recents.count == 2)
        windowA.refreshRecents()
        #expect(windowA.recents.count == 2)
        windowA.forget(try #require(windowA.recents.first { $0.name == one.url.lastPathComponent }))
        windowB.refreshRecents()
        #expect(windowB.recents.map(\.name) == [two.url.lastPathComponent])
        windowA.shutdown()
        windowB.shutdown()
    }

    @Test func aVaultOpenedWithoutAWindowDoesNotMakeTheDailyNoteOfItsHomePage() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try Vault.open(at: folder.url).setHomePage(.dailyNote)
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let vault = try Vault.open(at: folder.url)
        store.recents = [
            RecentVault(
                id: vault.id, name: vault.name, bookmark: try bookmarks.service.make(folder.url), lastOpened: Date())
        ]
        let model = makeModel(store: store, bookmarks: bookmarks)
        let opened = try #require(await model.openWindowless(vault.id))
        await opened.session.homeStartTask?.value
        #expect(opened.session.root.item(at: "A.md") != nil && opened.session.openNote == nil)
        #expect(!folder.exists("Journal"))
        #expect(store.lastVaultID == nil)
        opened.close()
        #expect(opened.session.isStopped)
    }

    @Test func aModelMadeEarlierOpensAVaultAddedLaterByID() async throws {
        let one = try TempFolder()
        let two = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let window = makeModel(store: store, bookmarks: bookmarks)
        let icon = makeModel(store: store, bookmarks: bookmarks)  // made before the vaults were remembered
        await window.open(folder: one.url)
        await window.open(folder: two.url)
        #expect(icon.recents.isEmpty)
        let id = try #require(store.recents.first { $0.name == one.url.lastPathComponent }?.id)
        #expect(await icon.open(recentID: id))
        #expect(icon.session?.vault.id == id)
        // Already open: nothing is opened again. An unknown vault is no vault.
        #expect(await icon.open(recentID: id))
        #expect(await icon.open(recentID: UUID()) == false)
        #expect(icon.session?.vault.id == id)
        window.shutdown()
        icon.shutdown()
    }

    @Test func userDefaultsStoreRoundTrips() throws {
        let scratch = TestDefaults("note62.tests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        let store = UserDefaultsVaultStore(defaults: defaults)
        let id = UUID()
        store.recents = [
            RecentVault(id: id, name: "V", bookmark: Data([1, 2]), lastOpened: Date(timeIntervalSince1970: 5))
        ]
        store.lastVaultID = id
        let reloaded = UserDefaultsVaultStore(defaults: defaults)
        #expect(reloaded.recents.first?.bookmark == Data([1, 2]))
        #expect(reloaded.lastVaultID == id)
        reloaded.lastVaultID = nil
        #expect(store.lastVaultID == nil)
    }

    @Test func forgettingAVaultTellsTheHostItIsUnavailable() async throws {
        let folder = try TempFolder()
        let model = makeModel(store: InMemoryVaultStore())
        var gone: [UUID] = []
        model.vaultsDidBecomeUnavailable = { gone += $0 }
        await model.open(folder: folder.url)
        let recent = try #require(model.recents.first)
        #expect(gone.isEmpty)
        model.closeVault()
        #expect(gone.isEmpty)
        model.forget(recent)
        #expect(gone == [recent.id])
    }

    @Test func aVaultWhoseFolderIsGoneOrUnreachableIsReportedUnavailable() async throws {
        let folder = try TempFolder()
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let model = makeModel(store: store, bookmarks: bookmarks)
        var gone: [UUID] = []
        model.vaultsDidBecomeUnavailable = { gone += $0 }
        await model.open(folder: folder.url)
        let recent = try #require(model.recents.first)
        model.closeVault()
        // Opened fine again: nothing is reported.
        await model.open(recent: recent)
        #expect(gone.isEmpty)
        model.closeVault()
        // The access is lost.
        bookmarks.broken = true
        await model.open(recent: recent)
        #expect(gone == [recent.id])
        // The folder is deleted.
        bookmarks.broken = false
        try FileManager.default.removeItem(at: folder.url)
        await model.open(recent: recent)
        #expect(gone == [recent.id, recent.id])
        // The entry stays in the list: the user may choose the folder again.
        #expect(model.recents.count == 1)
    }
}

extension AppModelTests {
    @Test func aVaultWithDamagedSettingsDoesNotOpenUntilTriedAgain() async throws {
        let folder = try TempFolder()
        let settings = folder.url.appendingPathComponent(".note62/settings.json")
        try FileManager.default.createDirectory(
            at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: settings)
        let model = makeModel()

        await model.open(folder: folder.url)
        #expect(model.session == nil)
        #expect(model.failure == .settingsDamaged(name: folder.url.lastPathComponent))
        #expect(model.failure?.canRetry == true)
        #expect(model.recents.isEmpty)

        try Data("{}".utf8).write(to: settings)
        model.failure = nil
        await model.retryOpening()
        #expect(model.failure == nil)
        #expect(model.session?.vault.name == folder.url.lastPathComponent)
        model.shutdown()
    }
}
