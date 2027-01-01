#if os(macOS)
import Foundation
import MCPKit
import Testing
import VaultKit

@testable import SharedUI

/// The last window closes and its vault stays open in the background (docs/09, "The vault after the last window").
@MainActor
@Suite struct WindowlessVaultClosingTests {
    private typealias Host = WindowlessVaultTests.Host

    /// A window with the vault of `host`, its index ready.
    private func window(_ host: Host) async throws -> (model: AppModel, session: VaultSession) {
        let model = host.makeModel()
        await model.restoreLastVault()
        let session = try #require(model.session)
        await session.waitForIndex()
        return (model, session)
    }

    private func close(_ model: AppModel, _ host: Host, isLast: Bool = true, appRuns: Bool = true) -> Bool {
        let stays = host.vault.keep(model, isLastWindow: isLast, appKeepsRunning: appRuns)
        if !stays { model.shutdown() }
        return stays
    }

    // MARK: The rule

    @Test func onlyTheVaultOfTheLastWindowStays() {
        let vault = UUID()
        func stays(_ id: UUID?, last: Bool = true, runs: Bool = true, _ remembered: [UUID]) -> Bool {
            WindowlessVault.staysOpen(id, isLastWindow: last, appKeepsRunning: runs, remembered: remembered)
        }
        #expect(stays(vault, [UUID(), vault]))
        // Another window is open; the app quits (no icon in the menu bar).
        #expect(!stays(vault, last: false, [vault]))
        #expect(!stays(vault, runs: false, [vault]))
        // The user closed the vault, or removed it from the list.
        #expect(!stays(nil, [vault]))
        #expect(!stays(vault, [UUID()]))
    }

    // MARK: Closing and opening again

    @Test func theSameVaultGoesOnAndTheNextWindowTakesIt() async throws {
        let host = try await Host()
        defer { host.stop() }
        let (model, session) = try await window(host)
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        #expect(await eventually { session.openNote?.path == "B.md" })
        #expect(await eventually { session.sync?.indicator == .synced })
        let index = try #require(session.index)

        #expect(close(model, host))
        #expect(close(model, host), "every part of the window asks")
        #expect(host.vault.isInBackground && host.vault.session === session && !session.isStopped)
        #expect(session.tabs.isEmpty && session.openNote == nil && session.note == .none)
        #expect(host.synchronizations == 1)
        #expect(await host.vault.openInBackground(isQuiet: false) === session)
        #expect(await host.vault.open() === session)

        // The index goes on.
        try host.rig.folder.write("C.md", "- [ ] new @2026-12-12\n")
        #expect(await eventually { session.root.item(at: "C.md") != nil })

        let handOver = try #require(host.vault.handOver(defaults: host.defaults))
        await handOver.start(defaults: host.defaults)
        host.vault.windowDidStart(handOver.model)
        #expect(handOver.model === model && model.session === session && session.index === index)
        #expect(session.tabs.map(\.path) == ["A.md", "B.md"] && session.activeTab?.path == "B.md")
        #expect(host.made.count == 1 && host.synchronizations == 1)
        #expect(!host.vault.isInBackground)

        // And once more, the tabs as they are now.
        session.open("A.md")
        #expect(close(model, host))
        let again = try #require(host.vault.handOver(defaults: host.defaults))
        await again.start(defaults: host.defaults)
        #expect(session.activeTab?.path == "A.md" && session.tabs.count == 2)
        #expect(host.synchronizations == 1)
    }

    @Test func typedTextIsOnTheDiskWhenTheWindowIsGone() async throws {
        let host = try await Host()
        defer { host.stop() }
        let (model, session) = try await window(host)
        session.open("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        _ = session.openNote?.editor.applyTextChange(to: "# B\ntyped just now\n")
        #expect(close(model, host))
        let text = try String(contentsOf: host.rig.folder.url.appendingPathComponent("B.md"), encoding: .utf8)
        #expect(withoutNewID(text) == "# B\ntyped just now\n")
    }

    @Test func aWindowClosedWhileTheVaultLoadsLeavesItWithoutTabs() async throws {
        let host = try await Host()
        defer { host.stop() }
        let model = host.makeModel()
        let opening = Task { await model.startWindow(defaults: host.defaults) }
        #expect(await eventually { model.session != nil })
        let session = try #require(model.session)
        #expect(close(model, host))
        opening.cancel()
        await opening.value
        await session.waitForIndex()
        #expect(!session.isStopped && !session.isLoading && session.tabs.isEmpty)
        #expect(host.synchronizations == 1)
    }

    @Test func aVaultThatDoesNotStayIsClosedAsBefore() async throws {
        let host = try await Host()
        defer { host.stop() }
        let (first, firstSession) = try await window(host)
        let (second, secondSession) = try await window(host)
        #expect(!close(first, host, isLast: false))
        #expect(firstSession.isStopped && host.vault.model == nil)
        #expect(close(second, host))
        #expect(!secondSession.isStopped && host.synchronizations == 1)
        host.vault.close()

        let (quitting, session) = try await window(host)
        #expect(!close(quitting, host, appRuns: false))
        #expect(session.isStopped && host.synchronizations == 0)

        let (closed, _) = try await window(host)
        closed.closeVault()
        #expect(!close(closed, host))
        #expect(host.vault.model == nil && host.store.lastVaultID == nil)
    }

    @Test func theVaultOfTheLastWindowIsTheOneTheNextWindowOpens() async throws {
        let host = try await Host()
        defer { host.stop() }
        let (model, session) = try await window(host)
        // Another window opened another vault since, and closed first.
        host.store.lastVaultID = UUID()
        #expect(close(model, host))
        #expect(host.store.lastVaultID == session.vault.id)
        #expect(host.vault.handOver(defaults: host.defaults) != nil)
    }

    // MARK: Locked notes

    @Test func theNotesLockWithTheWindow() async throws {
        let host = try await Host(locks: lockServices())
        defer { host.stop() }
        let (model, session) = try await window(host)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("B.md")
        try await session.locks.unlock(password: "pw")
        session.open("B.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        #expect(close(model, host))
        #expect(session.locks.state == .locked && session.openNote == nil && !session.isStopped)
        #expect(!session.locks.lockBlocked)

        let handOver = try #require(host.vault.handOver(defaults: host.defaults))
        await handOver.start(defaults: host.defaults)
        #expect(session.note == .locked(path: "B.md.n62lock"))
    }

    @Test func aJournalClosesWithTheWindowAlsoAfterWorkThatHeldTheKey() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.entry)
        session.holdLockedKey()
        session.leaveWindow()
        #expect(session.openNote == nil && session.note == .none)
        session.releaseLockedKey()
        #expect(await eventually(timeout: 5) { session.locks.state == .locked })
        try await session.locks.unlock(password: "pw")
        #expect(!session.canRead(JournalFixture.entry))
    }

    // MARK: The MCP server

    @Test func theMCPServerServesTheVaultWithoutAPause() async throws {
        let host = try await Host()
        defer { host.stop() }
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        let scratch = TestDefaults("windowless-closing-mcp")
        scratch.defaults.set(Int(port), forKey: McpServerModel.portKey)
        scratch.defaults.set(true, forKey: McpServerModel.enabledKey)
        let mcp = McpServerModel(store: InMemoryMCPTokenStore("token"), defaults: scratch.defaults)
        mcp.supportDirectory = nil
        var requests = 0
        mcp.modelWithoutWindow = {
            requests += 1
            return nil
        }
        defer { mcp.setEnabled(false) }
        let (model, session) = try await window(host)
        mcp.startIfEnabled()
        mcp.attach(session: session, owner: model)
        let server = try #require(mcp.externalServer)

        mcp.detach(owner: model, staysOpen: close(model, host))
        #expect(mcp.servesWithoutWindow && mcp.servedVaultName != nil)
        #expect(mcp.attached?.session.value === session && mcp.externalServer === server)
        // What the background does next changes nothing.
        mcp.startWithoutWindow()
        #expect(requests == 0)

        let handOver = try #require(host.vault.handOver(defaults: host.defaults))
        await handOver.start(defaults: host.defaults)
        mcp.attach(session: session, owner: model, isForeground: false)
        #expect(!mcp.servesWithoutWindow && mcp.servedVaultName != nil && mcp.externalServer === server)

        // Closed on purpose: nothing is served.
        model.closeVault()
        mcp.attach(session: nil, owner: model)
        mcp.detach(owner: model, staysOpen: close(model, host))
        #expect(mcp.servedVaultName == nil && !mcp.servesWithoutWindow)
    }
}
#endif
