import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// An intent that runs without a window (docs/10, "App Intents"): which session it gets, when the vault it opened is
/// closed again, and that its result does not wait for the synchronization.
@MainActor
@Suite struct IntentVaultsTests {
    /// The work after the result, held back until a test lets it run.
    @MainActor private final class Later {
        var jobs: [@MainActor () async -> Void] = []

        func run() async {
            while !jobs.isEmpty { await jobs.removeFirst()() }
        }
    }

    private struct Boom: Error {}

    private func vaults(_ harness: Harness, _ later: Later, attempts: Int = 200) -> IntentVaults {
        IntentVaults(
            service: harness.service, attempts: attempts, pause: { try await Task.sleep(for: .milliseconds(5)) },
            finish: { later.jobs.append($0) })
    }

    @Test func theWindowThatHasTheVaultIsUsedAndNothingIsOpened() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        var opened = 0
        harness.service.openForAction = { _ in
            opened += 1
            return nil
        }
        var sent = 0
        harness.service.sendChanges = { _ in
            sent += 1
            return true
        }
        let later = Later()
        let vaults = vaults(harness, later)
        let used = try await vaults.run(in: harness.session.vault.id, needsIndex: true, writes: true) { $0 }
        #expect(used === harness.session && opened == 0)
        // The result is there before anything is sent: an intent that wrote must not run out of time and be repeated.
        #expect(sent == 0)
        await later.run()
        #expect(sent == 1 && !harness.session.isStopped)
    }

    @Test func aVaultWithoutAWindowIsOpenedOnceForIntentsThatFollowEachOther() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        var (opened, closed, sent) = (0, 0, 0)
        harness.service.openForAction = { _ in
            opened += 1
            return BackgroundVault(session: harness.session) { closed += 1 }
        }
        harness.service.sendChanges = { _ in
            sent += 1
            return true
        }
        let later = Later()
        let vaults = vaults(harness, later)
        let id = harness.session.vault.id
        _ = try await vaults.run(in: id, needsIndex: false, writes: true) { try await $0.intentAddToInbox("one") }
        _ = try await vaults.run(in: id, needsIndex: false, writes: true) { try await $0.intentAddToInbox("two") }
        #expect(opened == 1 && closed == 0 && sent == 0)
        await later.run()
        #expect(closed == 1 && sent == 1)
        #expect(harness.folder.exists("Inbox/one.md") && harness.folder.exists("Inbox/two.md"))
        // The next one opens it again.
        _ = try await vaults.run(in: id, needsIndex: false, writes: false) { $0.vault.id }
        await later.run()
        #expect(opened == 2 && closed == 2 && sent == 1)
    }

    @Test func aFailureAndAVaultThatDoesNotOpenLeaveNothingOpen() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        var closed = 0
        harness.service.openForAction = { _ in BackgroundVault(session: harness.session) { closed += 1 } }
        let later = Later()
        let vaults = vaults(harness, later)
        let id = harness.session.vault.id
        await #expect(throws: Boom.self) {
            try await vaults.run(in: id, needsIndex: false, writes: true) { _ in throw Boom() }
        }
        await later.run()
        #expect(closed == 1)
        harness.service.openForAction = { _ in nil }
        await #expect(throws: NoteIntentFailure.noVault) {
            try await vaults.run(in: id, needsIndex: false, writes: true) { _ in }
        }
    }

    /// The Mac: a button of a notification waits for a window there, so the service opens nothing by itself.
    @Test func theAppMayOpenTheVaultInAWayOfItsOwn() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        var closed = 0
        let later = Later()
        let vaults = IntentVaults(
            service: harness.service, open: { _ in BackgroundVault(session: harness.session) { closed += 1 } },
            attempts: 200, pause: { try await Task.sleep(for: .milliseconds(5)) }, finish: { later.jobs.append($0) })
        let used = try await vaults.run(in: harness.session.vault.id, needsIndex: false, writes: false) { $0 }
        #expect(used === harness.session && harness.service.openForAction == nil)
        await later.run()
        #expect(closed == 1)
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
        let model = AppModel(
            store: store, bookmarks: bookmarks.service, welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "") },
            watcherBackend: .polling(interval: 0.1))
        let opened = try #require(await model.openWindowless(vault.id))
        await opened.session.homeStartTask?.value
        #expect(opened.session.root.item(at: "A.md") != nil && opened.session.openNote == nil)
        #expect(!folder.exists("Journal"))
        #expect(store.lastVaultID == nil)
        opened.close()
        #expect(opened.session.isStopped)
    }

    @Test func aVaultThatOpensTooLateIsClosedAndTheIntentDoesNothing() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        var closed = 0
        var gate: CheckedContinuation<Void, Never>?
        harness.service.openForAction = { _ in
            await withCheckedContinuation { gate = $0 }
            return BackgroundVault(session: harness.session) { closed += 1 }
        }
        let later = Later()
        let vaults = vaults(harness, later, attempts: 5)
        var worked = false
        await #expect(throws: NoteIntentFailure.indexNotReady) {
            try await vaults.run(in: harness.session.vault.id, needsIndex: false, writes: true) { _ in worked = true }
        }
        await later.run()
        #expect(closed == 0)
        gate?.resume()
        #expect(await eventually { closed == 1 })
        #expect(!worked)
    }

    @Test func whatAWindowWroteWhileTheVaultWasStillOpeningIsSent() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        var gate: CheckedContinuation<Void, Never>?
        var closed = 0
        harness.service.openForAction = { _ in
            await withCheckedContinuation { gate = $0 }
            return BackgroundVault(session: harness.session) { closed += 1 }
        }
        var sent: [VaultSession] = []
        harness.service.sendChanges = {
            sent.append($0)
            return true
        }
        let later = Later()
        // The window becomes ready while the intent waits.
        let vaults = IntentVaults(
            service: harness.service, attempts: 200,
            pause: {
                harness.service.attach(harness.session)
                try await Task.sleep(for: .milliseconds(5))
            }, finish: { later.jobs.append($0) })
        let used = try await vaults.run(in: harness.session.vault.id, needsIndex: false, writes: true) { $0 }
        await later.run()
        #expect(sent.count == 1 && sent.first === used && closed == 0)
        gate?.resume()
        #expect(await eventually { closed == 1 })
    }

    /// The vault of an intent and the same vault opened by a window at that moment: one synchronization, and the end
    /// of the intent neither stops it nor closes the window.
    @Test func aWindowThatOpensTheVaultMeanwhileKeepsItAndItsSynchronization() async throws {
        let rig = try await Rig()
        let harness = try await Harness(["x.md": "x\n"])
        defer { harness.stop() }
        func open() async -> VaultSession {
            let session = VaultSession(
                vault: rig.vault, watcherBackend: .polling(interval: 0.1), sync: rig.services)
            await session.start()
            return session
        }
        var background: VaultSession?
        harness.service.openForAction = { _ in
            let session = await open()
            background = session
            return BackgroundVault(session: session) { session.stop() }
        }
        let later = Later()
        let vaults = vaults(harness, later)
        var window: VaultSession?
        let path = try await vaults.run(in: rig.vault.id, needsIndex: false, writes: true) { session in
            let shown = await open()
            window = shown
            harness.service.attach(shown)
            return try await session.intentAddToInbox("from the intent")
        }
        let shown = try #require(window)
        defer { shown.stop() }
        let service = try #require(shown.sync)
        #expect(background?.sync === service && service.attachments == 2)
        await later.run()
        #expect(background?.isStopped == true)
        #expect(!shown.isStopped && service.attachments == 1)
        #expect(await eventually { service.indicator == .synced })
        #expect(await rig.backend.server.text(path)?.contains("from the intent") == true)
        // The service still runs for the window.
        _ = try await vaults.run(in: rig.vault.id, needsIndex: false, writes: true) {
            #expect($0 === shown)
            return try await $0.intentAddToInbox("second")
        }
        await later.run()
        #expect(await rig.backend.server.text("Inbox/second.md")?.contains("second") == true)
    }

    @Test func aCancelledIntentWritesNothingInAWindowThatIsReady() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let vaults = vaults(harness, Later())
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await vaults.run(in: harness.session.vault.id, needsIndex: false, writes: true) {
                try await $0.intentAddToInbox("cancelled")
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!harness.folder.exists("Inbox/cancelled.md"))
    }

    @Test func whatIsWrittenIntoTheOpenNoteIsOnTheDiskBeforeTheAppSleeps() async throws {
        let harness = try await Harness(["a.md": "a\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        harness.session.open("a.md")
        #expect(await eventually { harness.session.openNote?.path == "a.md" })
        let vaults = vaults(harness, Later())
        let id = IntentNoteID.path(vault: harness.session.vault.id, path: "a.md")
        _ = try await vaults.run(in: harness.session.vault.id, needsIndex: true, writes: true) {
            try await $0.intentAppend("more", to: id)
        }
        #expect(try harness.read("a.md").hasSuffix("a\n\nmore\n"))
    }
}
