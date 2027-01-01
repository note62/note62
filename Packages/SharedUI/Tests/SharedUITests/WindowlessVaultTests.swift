#if os(macOS)
import Foundation
import MCPKit
import SyncKit
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// The vault opened in the background after a start at login, and the window that takes it over (docs/09).
@MainActor
@Suite struct WindowlessVaultTests {
    // MARK: Which vault opens

    private static func recent(_ id: UUID) -> RecentVault {
        RecentVault(id: id, name: "Notes", bookmark: Data(), lastOpened: Date(timeIntervalSince1970: 0))
    }

    @Test func onlyAQuietStartOpensTheVaultUsedLast() {
        let (last, other) = (Self.recent(UUID()), Self.recent(UUID()))
        func vault(
            isQuiet: Bool = true, last id: UUID?, _ recents: [RecentVault], canOpen: Bool = true
        ) -> RecentVault? {
            LoginStart.vaultToOpen(isQuiet: isQuiet, lastVault: id, recents: recents, canOpen: { _ in canOpen })
        }
        #expect(vault(last: last.id, [other, last]) == last)
        #expect(vault(isQuiet: false, last: last.id, [other, last]) == nil)
        // No vault yet, one that was closed, one that is not remembered any more.
        #expect(vault(last: nil, []) == nil)
        #expect(vault(last: nil, [other]) == nil)
        #expect(vault(last: last.id, [other]) == nil)
        // The folder is missing or its disk is not connected.
        #expect(vault(last: last.id, [last], canOpen: false) == nil)
    }

    @Test func nothingIsAskedBeforeAWindowIsThere() {
        var start = LoginStart()
        #expect(start.mayAsk(hasWindow: false))
        _ = start.launched(
            by: {
                let event = NSAppleEventDescriptor(
                    eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                    targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                    transactionID: AETransactionID(kAnyTransactionID))
                event.setParam(
                    NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)),
                    forKeyword: AEKeyword(keyAEPropData))
                return event
            }())
        // A restored window is about to be closed.
        #expect(!start.mayAsk(hasWindow: true) && !start.isSettled)
        _ = start.windowsRestored()
        #expect(start.isSettled)
        #expect(!start.mayAsk(hasWindow: false))
        #expect(start.mayAsk(hasWindow: true))
    }

    // MARK: The owner

    /// The app around the owner: the remembered vaults, the models it makes and the synchronization.
    @MainActor final class Host {
        let rig: Rig
        let store = InMemoryVaultStore()
        let workspaces = MemoryWorkspaceStore()
        let preferences = TestDefaults("windowless")
        let asked = Asked()
        let indexes: TempFolder
        let locks: LockServices
        private(set) var made: [AppModel] = []
        /// Called in the middle of an opening.
        var willOpen: @MainActor () -> Void = {}
        private(set) lazy var vault = WindowlessVault { [unowned self] in makeModel() }

        final class Asked: @unchecked Sendable {
            private let lock = NSLock()
            private var loud = false
            var happened: Bool { lock.withLock { loud } }
            func note() { lock.withLock { loud = true } }
        }

        init(
            _ files: [String: String] = ["A.md": "# A\n- [ ] pay @2026-12-12\n", "B.md": "# B\n"],
            locks: LockServices = LockServices()
        ) async throws {
            self.locks = locks
            rig = try await Rig(files: files)
            indexes = try TempFolder()
            store.recents = [
                RecentVault(
                    id: rig.vault.id, name: "Notes", bookmark: Data(rig.folder.url.path.utf8), lastOpened: Date())
            ]
            store.lastVaultID = rig.vault.id
        }

        func makeModel() -> AppModel {
            let resolve: @Sendable (Data) throws -> (url: URL, isStale: Bool) = { data in
                (URL(fileURLWithPath: String(bytes: data, encoding: .utf8) ?? "", isDirectory: true), false)
            }
            let asked = asked
            let model = AppModel(
                store: store,
                bookmarks: BookmarkService(
                    make: { Data($0.path.utf8) },
                    resolve: {
                        asked.note()
                        return try resolve($0)
                    }, resolveQuietly: resolve),
                welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
                watcherBackend: .polling(interval: 0.1),
                indexLocation: .directory(indexes.url.appendingPathComponent(UUID().uuidString)),
                workspaceStore: workspaces, lockServices: locks, syncServices: rig.services)
            model.vaultWillOpen = { [weak self] _ in self?.willOpen() }
            made.append(model)
            return model
        }

        var defaults: UserDefaults { preferences.defaults }
        /// How many sessions of the vault use its synchronization.
        var synchronizations: Int {
            SyncService.sharedServices.filter { $0.vault.id == rig.vault.id }.map(\.attachments).reduce(0, +)
        }

        func stop() { made.forEach { $0.shutdown() } }
    }

    @Test func aWindowOpenedLaterTakesTheOpenVault() async throws {
        let host = try await Host()
        defer { host.stop() }
        let session = try #require(await host.vault.openInBackground(isQuiet: true))
        await session.waitForIndex()
        #expect(host.vault.isInBackground)
        #expect(!host.asked.happened, "nothing that may ask the user")
        #expect(session.tabs.isEmpty)
        #expect(await eventually { session.sync?.indicator == .synced })
        let runs = session.sync?.runCount

        let handOver = try #require(host.vault.handOver(defaults: host.defaults))
        #expect(!handOver.isOpening)
        await handOver.start(defaults: host.defaults)
        host.vault.windowDidStart(handOver.model)
        #expect(handOver.model.session === session)
        #expect(!session.isStopped)
        #expect(host.made.count == 1, "one model, so one session and one index")
        #expect(host.synchronizations == 1)
        #expect(session.sync?.runCount == runs)
        // Nothing is left behind, and a second window makes its own.
        #expect(host.vault.model == nil && !host.vault.isInBackground)
        #expect(host.vault.handOver(defaults: host.defaults) == nil)
    }

    @Test func aWindowThatComesWhileTheVaultOpensGetsTheSameOne() async throws {
        let host = try await Host()
        defer { host.stop() }
        // The window comes exactly in the middle of the opening.
        var taken: WindowlessVault.HandOver?
        host.willOpen = {
            #expect(host.vault.model?.isOpening == true)
            taken = host.vault.handOver(defaults: host.defaults)
        }
        let background = Task { await host.vault.openInBackground(isQuiet: true) }
        #expect(await eventually { taken != nil })
        let handOver = try #require(taken)
        // The desk and the MCP server ask in between: they wait for the same opening.
        async let desk = host.vault.open()
        await handOver.start(defaults: host.defaults)
        let session = try #require(handOver.model.session)
        #expect(await desk === session)
        #expect(await background.value == nil, "the window has it: nothing runs for it in the background")
        host.vault.windowDidStart(handOver.model)
        await session.waitForIndex()
        #expect(!session.isLoading && !session.isStopped)
        #expect(host.made.count == 1)
        #expect(host.synchronizations == 1)
    }

    @Test func theWindowGetsItsTabsAndTheBackgroundLeavesThemAlone() async throws {
        let host = try await Host()
        defer { host.stop() }
        let before = host.makeModel()
        await before.restoreLastVault(start: .restoreTabs)
        before.session?.open("A.md")
        before.session?.open("B.md", inNewTab: true)
        before.shutdown()

        // Opened and closed without a window: the stored tabs stay.
        _ = try #require(await host.vault.openInBackground(isQuiet: true))
        host.vault.close()
        let session = try #require(await host.vault.openInBackground(isQuiet: true))
        #expect(session.tabs.isEmpty)
        let handOver = try #require(host.vault.handOver(defaults: host.defaults))
        await handOver.start(defaults: host.defaults)
        #expect(session.tabs.map(\.path) == ["A.md", "B.md"])
        #expect(session.activeTab?.path == "B.md")
        // Only once: the tabs the user has now are not replaced.
        session.open("A.md")
        await handOver.model.startWindow(defaults: host.defaults)
        #expect(session.activeTab?.path == "A.md")
    }

    @Test func aVaultThatCannotBeReachedOpensNothingAndCreatesNothing() async throws {
        let host = try await Host()
        defer { host.stop() }
        try FileManager.default.removeItem(at: host.rig.folder.url)
        #expect(await host.vault.openInBackground(isQuiet: true) == nil)
        #expect(host.vault.model == nil && !host.vault.isInBackground)
        #expect(!FileManager.default.fileExists(atPath: host.rig.folder.url.path))
        // The window finds the same state as after any start and says what is wrong.
        #expect(host.vault.handOver(defaults: host.defaults) == nil)
        let window = host.makeModel()
        await window.startWindow(defaults: host.defaults)
        #expect(window.failure == .folderMissing(name: "Notes"))
        #expect(host.store.lastVaultID == host.rig.vault.id)
    }

    @Test func aFailureOfTheBackgroundIsNotShownButTriedAgainByTheWindow() async throws {
        let host = try await Host()
        defer { host.stop() }
        let config = host.rig.folder.url.appendingPathComponent(".note62/vault.json")
        let good = try Data(contentsOf: config)
        try Data(#"{"formatVersion": 9999}"#.utf8).write(to: config)
        #expect(await host.vault.openInBackground(isQuiet: true) == nil)
        #expect(host.vault.model?.failure == nil)
        #expect(!host.vault.isInBackground)
        #expect(host.vault.handOver(defaults: host.defaults) == nil)
        try good.write(to: config)
        // The desk opens it for the user later.
        #expect(await host.vault.open() != nil)
    }

    @Test func aNormalStartOpensNothing() async throws {
        let host = try await Host()
        defer { host.stop() }
        #expect(await host.vault.openInBackground(isQuiet: false) == nil)
        #expect(host.vault.model == nil)
    }

    @Test func aWindowThatStartsEmptyOpensTheVaultOnlyAfterTheBackgroundClosedIt() async throws {
        let host = try await Host()
        defer { host.stop() }
        host.defaults.set(StartupBehavior.empty.rawValue, forKey: StartupBehavior.storageKey)
        let background = try #require(await host.vault.openInBackground(isQuiet: true))
        #expect(host.vault.handOver(defaults: host.defaults) == nil)
        #expect(!background.isStopped)

        let window = host.makeModel()
        var open = [Bool]()
        window.vaultWillOpen = {
            host.vault.windowWillOpen($0)
            open.append(!background.isStopped)
        }
        await window.restoreLastVault()
        #expect(open == [false])
        #expect(window.session != nil && host.vault.model == nil)
        #expect(host.synchronizations == 1)
    }

    // MARK: What runs for it

    @Test func theMCPServerKeepsServingTheVaultTheWindowTakes() async throws {
        let host = try await Host()
        defer { host.stop() }
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        let scratch = TestDefaults("windowless-mcp")
        scratch.defaults.set(Int(port), forKey: McpServerModel.portKey)
        scratch.defaults.set(true, forKey: McpServerModel.enabledKey)
        let model = McpServerModel(store: InMemoryMCPTokenStore("token"), defaults: scratch.defaults)
        model.supportDirectory = nil
        model.modelWithoutWindow = {
            await host.vault.open(quietly: true) == nil ? nil : host.vault.model
        }
        defer { model.setEnabled(false) }

        let session = try #require(await host.vault.openInBackground(isQuiet: true))
        model.startWithoutWindow()
        #expect(await eventually { model.servedVaultName != nil })
        let server = try #require(model.externalServer)

        let handOver = try #require(host.vault.handOver(defaults: host.defaults))
        await handOver.start(defaults: host.defaults)
        // What the window does when it appears.
        model.startIfEnabled()
        model.attach(session: handOver.model.session, owner: handOver.model, isForeground: false)
        #expect(model.externalServer === server)
        #expect(!model.servesWithoutWindow)
        #expect(model.attached?.session.value === session)
        #expect(model.servedVaultName != nil)
    }

    @Test func remindersArePlannedWithoutAWindowAndNothingIsAsked() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        var mayAsk = false
        harness.service.mayAskPermission = { mayAsk }
        harness.center.status = .notDetermined
        harness.service.attachWithoutWindow(harness.session)
        await harness.service.replan()
        #expect(harness.center.asked == 0 && harness.center.pending.isEmpty)
        // A click waits for a window, and work for a moment leaves the vault attached.
        #expect(harness.service.session(of: harness.session.vault.id) == nil)
        await harness.service.withWindowless(harness.session) {}

        harness.center.status = .authorized
        await harness.service.replan()
        #expect(harness.center.pending.count == 1)

        // The window takes the vault over.
        harness.service.detach(harness.session, keepingFailures: true)
        harness.service.attach(harness.session)
        #expect(harness.service.session(of: harness.session.vault.id) === harness.session)
        mayAsk = true
        harness.center.status = .notDetermined
        await harness.service.replan()
        #expect(harness.center.asked == 1)
    }

    @Test func workThatEndsAfterTheHandoverLeavesTheVaultToItsOwner() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        let (service, session) = (harness.service, harness.session)
        func window() -> VaultSession? { service.session(of: session.vault.id) }
        // An intent began in the background vault, a window took it over, and then the intent sends what it wrote.
        service.attachWithoutWindow(session)
        service.detach(session, keepingFailures: true)
        service.attach(session)
        await service.withWindowless(session) { #expect(window() === session) }
        #expect(window() === session)

        // The window comes while the intent works in a vault that only it had attached.
        service.detach(session)
        await service.withWindowless(session) { service.attach(session) }
        #expect(window() === session)

        // So does the vault opened at login: it stays without a window, and attached.
        service.detach(session)
        await service.withWindowless(session) { service.attachWithoutWindow(session) }
        #expect(window() == nil)
        let plans = harness.center.replaced.count
        try harness.folder.write("B.md", "- [ ] pay @2026-12-11 15:30\n")
        await service.replanFromDisk()
        #expect(harness.center.replaced.count == plans + 1)

        // Attached for the work only, it goes with it.
        service.detach(session)
        await service.withWindowless(session) {}
        try harness.folder.write("C.md", "- [ ] send @2026-12-11 16:30\n")
        await service.replanFromDisk()
        #expect(harness.center.pending.count == 2)
    }
}
#endif
