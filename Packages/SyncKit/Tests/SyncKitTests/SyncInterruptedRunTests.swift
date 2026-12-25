import Foundation
import Testing

@testable import SyncKit

/// No conflict that nobody caused: after an app that ended during a run, and after an upload whose answer was lost.
@Suite struct SyncInterruptedRunTests {
    private let server = InMemoryRemoteServer()
    private let clock = TestClock()

    /// Keeps the state as it was last saved, like a process that is ended.
    private actor Saves: SyncStateStorage {
        private let inner = InMemoryStateStorage()
        private(set) var count = 0
        func loadState() async -> SyncState? { await inner.loadState() }
        func saveState(_ state: SyncState) async {
            count += 1
            await inner.saveState(state)
        }
        func baseContent(hash: String) async -> Data? { await inner.baseContent(hash: hash) }
        func saveBaseContent(_ data: Data, hash: String) async { await inner.saveBaseContent(data, hash: hash) }
        func pruneBaseContent(keeping hashes: Set<String>) async { await inner.pruneBaseContent(keeping: hashes) }
    }

    private func engine(_ local: InMemoryLocalStore, _ storage: Saves, _ adapter: any SyncAdapter) -> SyncEngine {
        SyncEngine(
            local: local, adapter: adapter, storage: storage, options: SyncOptions(deviceName: "Phone"),
            clock: { [clock] in clock.now })
    }

    private func edit(_ local: InMemoryLocalStore, _ path: String, _ text: String) async {
        clock.advance(by: 10)
        await local.put(path, text)
    }

    private func adapters(encrypted: Bool) async throws -> (any SyncAdapter, any SyncAdapter) {
        guard encrypted else {
            return (InMemorySyncAdapter(server: server), InMemorySyncAdapter(server: server))
        }
        let created = try await createVault(on: server)
        let opened = try await openVault(on: server)
        return (created.adapter, opened.adapter)
    }

    @Test(arguments: [false, true]) func anOverwrittenFileIsRecordedAtOnce(encrypted: Bool) async throws {
        let (first, second) = try await adapters(encrypted: encrypted)
        let mac = TestDevice("Mac", clock: clock, adapter: first, hooks: AdapterHooks())
        let local = InMemoryLocalStore(clock: clock)
        let storage = Saves()
        await mac.edit("note.md", "Meet at\n")
        await mac.edit("z.md", "z\n")
        try await mac.sync()
        try await engine(local, storage, second).sync()

        await mac.edit("note.md", "Meet at ten\n")
        await mac.edit("z.md", "z2\n")
        try await mac.sync()
        // The app ends right after `note.md` was replaced: nothing saved later survives.
        let hooks = AdapterHooks()
        let before = try #require(await storage.loadState())
        let ending = engine(local, storage, FaultInjectingAdapter(second, hooks: hooks))
        let saved = Box()
        hooks.setInterleave { operation, _ in
            if operation == "read", await local.text("note.md") == "Meet at ten\n" {
                await saved.keep(await storage.loadState())
            }
        }
        try await ending.sync()
        let kept = await saved.state
        await storage.saveState(try #require(kept ?? before))

        await mac.edit("note.md", "Meet at noon, room 2\n")
        try await mac.sync()
        let report = try await engine(local, storage, second).sync()
        #expect(report.conflicts == [])
        #expect(await local.text("note.md") == "Meet at noon, room 2\n")
    }

    private actor Box {
        private(set) var state: SyncState?
        func keep(_ new: SyncState?) { if state == nil { state = new } }
    }

    @Test func aFirstDownloadDoesNotSaveTheStateForEveryFile() async throws {
        for index in 1...100 { await server.put("note\(index).md", "\(index)\n") }
        let storage = Saves()
        try await engine(InMemoryLocalStore(clock: clock), storage, InMemorySyncAdapter(server: server)).sync()
        #expect(await storage.count <= 7)
    }

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func goingOnTypingAfterALostAnswerIsNoConflict(encrypted: Bool, known: Bool) async throws {
        let (first, _) = try await adapters(encrypted: encrypted)
        let hooks = AdapterHooks()
        let mac = TestDevice("Mac", clock: clock, adapter: FaultInjectingAdapter(first, hooks: hooks), hooks: hooks)
        if known {
            await mac.edit("note.md", "Meet\n")
            try await mac.sync()
        }
        await mac.edit("note.md", "Meet at te\n")
        hooks.setFault { operation, _ in operation == "write" ? .networkAfter : nil }
        await #expect(throws: (any Error).self) { try await mac.sync() }
        hooks.setFault(nil)

        await mac.edit("note.md", "Meet at ten\n")
        let report = try await mac.sync()
        #expect(report.conflicts == [])
        #expect(report.uploaded == ["note.md"])
        #expect(await mac.local.paths() == ["note.md"])
        #expect(try #require(await mac.storage.loadState()).sending.isEmpty)
    }

    /// The app ends while it waits for the answer: the hash was saved before the upload.
    @Test func theContentBeingSentIsSavedBeforeTheUpload() async throws {
        let hooks = AdapterHooks()
        let adapter = FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks)
        let local = InMemoryLocalStore(clock: clock)
        let storage = Saves()
        await edit(local, "note.md", "one\n")
        try await engine(local, storage, adapter).sync()
        await edit(local, "note.md", "two\n")
        let saved = Box()
        hooks.setInterleave { operation, _ in
            if operation == "write" { await saved.keep(await storage.loadState()) }
        }
        try await engine(local, storage, adapter).sync()
        let state = try #require(await saved.state)
        #expect(state.sending["note.md"] == ContentHash.sha256Hex(Data("two\n".utf8)))
    }

    /// The attempt to send belongs to the file that was there: once it is deleted, the same text coming from another
    /// device is a new file, never a reason to delete it or to write over it.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func anOldAttemptToSendSaysNothingAboutALaterFile(known: Bool, recreated: Bool) async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        await mac.edit("z.md", "z\n")
        if known { await mac.edit("note.md", "Meet\n") }
        try await mac.sync()
        await mac.edit("note.md", "Meet at ten\n")
        mac.hooks.setFault { operation, _ in operation == "write" ? .networkBefore : nil }
        await #expect(throws: (any Error).self) { try await mac.sync() }
        mac.hooks.setFault(nil)
        await mac.local.remove("note.md")
        try await mac.sync()

        if recreated { await mac.edit("note.md", "Something else\n") }
        await server.put("note.md", "Meet at ten\n")
        let report = try await mac.sync()
        #expect(report.deletedRemote == [])
        #expect(report.conflicts.count == (recreated ? 1 : 0))
        if !recreated { #expect(await mac.local.text("note.md") == "Meet at ten\n") }
    }

    /// The choice removes the local file during the run: the pending upload must not turn that into a deletion.
    @Test func takingTheServerVersionAfterALostFirstUploadDownloadsIt() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        await mac.edit("note.md", "Meet\n")
        mac.hooks.setFault { operation, _ in operation == "write" ? .networkAfter : nil }
        await #expect(throws: (any Error).self) { try await mac.sync() }
        mac.hooks.setFault(nil)

        await mac.edit("note.md", "Meet at ten\n")
        await mac.engine.setFirstSyncMode(.useServer)
        let report = try await mac.sync()
        #expect(report.deletedRemote == [])
        #expect(await mac.local.text("note.md") == "Meet\n")
    }

    @Test func anotherDevicesTextAfterALostAnswerIsStillAConflict() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        await mac.edit("note.md", "Meet\n")
        try await mac.sync()
        await mac.edit("note.md", "Meet at ten\n")
        mac.hooks.setFault { operation, _ in operation == "write" ? .networkBefore : nil }
        await #expect(throws: (any Error).self) { try await mac.sync() }
        mac.hooks.setFault(nil)

        await server.put("note.md", "Meet at noon\n")
        let report = try await mac.sync()
        #expect(report.conflicts.count == 1)
    }
}
