import Foundation
import Testing
import VaultKit

@testable import AgentKit
@testable import SharedUI
@testable import SyncKit

/// Where a remote agent differs from a local one: its paths, the notes it can see, and the changes that reach the vault.
@MainActor
@Suite struct AgentPanelRemoteFollowUpTests {
    @Test func theNotesAreSynchronizedBeforeTheConnectionIsMade() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let order = Order()
        setup.panel.attachSyncRuns(
            SyncReportFeed().stream(),
            syncPending: {
                order.note("sync")
                return .ready
            })
        setup.connector.serve(ScriptedACPAgent([[.text("Seen.")]]))
        setup.connector.onFirstConnect { order.note("connect") }
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Look"))
        #expect(order.events == ["sync", "connect"])
    }

    @Test func aFailedSynchronizationStopsTheStartAndNothingConnects() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failed })
        setup.connector.serve(ScriptedACPAgent([[.text("Never.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Look"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.connector.requests.isEmpty)
    }

    @Test func aNoteThatCouldNotBeSynchronizedStopsTheStartButAnotherOneDoesNot() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote?.path == "Garden.md" })
        setup.panel.refreshContext()
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failedFiles(["Garden.md"]) })
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Look"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.connector.requests.isEmpty)
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failedFiles(["Other.md"]) })
        setup.connector.serve(ScriptedACPAgent([[.text("Seen.")]]))
        #expect(await setup.ask("Again"))
        #expect(setup.answers == ["Seen."])
    }

    @Test func aChangeOfTheAgentOnTheServerEndsTheConnectionAndTheNextMessageGoesToTheNewOne() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let first = setup.connector.serve(ScriptedACPAgent([[.text("First.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        try await setup.settings.updateRemoteAgent(
            setup.agentID, name: "Server Agent", address: panelRemoteAddress, agentID: "other")
        setup.panel.applySettings()
        #expect(setup.panel.acp.run == nil)
        #expect(await eventually { first.closedWith.contains(ACPRemoteCloseCode.normal) })
        setup.connector.serve(ScriptedACPAgent([[.text("Second.")]]))
        #expect(await setup.ask("Two"))
        #expect(setup.connector.requests.count == 2)
        #expect(setup.connector.requests.last?.headers["X-Note62-Agent"] == "other")
        #expect(setup.answers == ["First.", "Second."])
    }

    @Test func theSynchronizationIsCheckedAgainstTheNoteTheMessageWasSentWith() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let gate = SyncGate(result: .failedFiles(["Garden.md"]))
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { await gate.wait() })
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote?.path == "Garden.md" })
        setup.panel.refreshContext()
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Look"
        setup.panel.send()
        #expect(await eventually { gate.waiting })
        // The person looks at another note while the synchronization runs.
        setup.session.open("Secret/Plan.md")
        #expect(await eventually { setup.session.openNote?.path == "Secret/Plan.md" })
        setup.panel.refreshContext()
        gate.release()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.connector.requests.isEmpty)
    }

    @Test func aStartThatWasOvertakenDoesNotTouchTheConnectionOfTheNewConversation() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let gate = SyncGate(result: .ready, blocking: 1)
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { await gate.wait() })
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Old"
        setup.panel.send()
        #expect(await eventually { gate.waiting })
        setup.panel.newConversation()
        setup.connector.serve(ScriptedACPAgent([[.text("New."), .text(" Done.")], [.text("Again.")]]))
        #expect(await setup.ask("New"))
        #expect(setup.connector.requests.count == 1)
        gate.release()
        // The old start resumes, finds the conversation gone and leaves the new one's link alone.
        #expect(await eventually { !gate.waiting })
        for _ in 0..<5 { await Task.yield() }
        #expect(setup.panel.remoteConnection.status == .connected)
        #expect(await setup.ask("More"))
        #expect(setup.connector.requests.count == 1)
        #expect(setup.answers.last == "Again.")
    }

    @Test func anEditBetweenMessagesMakesTheConnectionAgainWithAFreshCopyAndTheConversation() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        let syncs = CallCounter()
        setup.panel.attachSyncRuns(
            feed.stream(),
            syncPending: {
                syncs.add()
                // The synchronization uploads the edit the person made after the first answer.
                feed.publish(SyncPull(paths: [], uploaded: ["Garden.md"]))
                return .ready
            })
        let first = setup.connector.serve(ScriptedACPAgent([[.text("First.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        #expect(syncs.count == 1)
        try setup.folder.write("Garden.md", "# Garden\n\nA new line\n")
        let second = ScriptedACPAgent([[.text("Second.")]])
        setup.connector.serve(second)
        #expect(await eventually { setup.panel.acp.remote.localChanges })
        #expect(await setup.ask("Two"))
        #expect(setup.connector.requests.count == 2)
        #expect(await eventually { first.closedWith.contains(ACPRemoteCloseCode.normal) })
        // The new connection gets the earlier talk as context, and the message only once.
        let texts = promptTexts(second)
        #expect(texts.contains { $0.contains("One") && $0.contains("First.") })
        #expect(texts.filter { $0 == "Two" }.count == 1)
        #expect(setup.answers == ["First.", "Second."])
    }

    @Test func aFailedSynchronizationBetweenMessagesIsTriedAgainWithTheNextOne() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        let outcomes = Outcomes([.ready, .failed, .ready])
        setup.panel.attachSyncRuns(
            feed.stream(),
            syncPending: {
                let outcome = outcomes.next()
                if outcome == .ready { feed.publish(SyncPull(paths: [], uploaded: ["Garden.md"])) }
                return outcome
            })
        setup.connector.serve(ScriptedACPAgent([[.text("First.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        try setup.folder.write("Garden.md", "# Garden\n\nEdit\n")
        #expect(await eventually { setup.panel.acp.remote.localChanges })
        #expect(await setup.ask("Two"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.panel.acp.remote.localChanges)
        // The edit is still not on the server: the next message synchronizes again and connects with a fresh copy.
        let second = ScriptedACPAgent([[.text("Second.")]])
        setup.connector.serve(second)
        #expect(await setup.ask("Three"))
        #expect(setup.connector.requests.count == 2)
        #expect(setup.answers == ["First.", "Second."])
    }

    @Test func aTargetThatChangesWhileTheConnectionIsMadeIsNeverUsed() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let settings = setup.settings
        let id = setup.agentID
        let old = setup.connector.serve(ScriptedACPAgent([[.text("Old.")]]))
        setup.connector.serve(ScriptedACPAgent([[.text("New.")]]))
        // The agent of the server is changed in the settings while the connection is being opened.
        setup.connector.onFirstConnect {
            try? await settings.updateRemoteAgent(
                id, name: "Server Agent", address: panelRemoteAddress, agentID: "other")
        }
        setup.panel.selectBackend(.remote(id))
        #expect(await setup.ask("Hi"))
        #expect(setup.connector.requests.count == 2)
        #expect(setup.connector.requests.last?.headers["X-Note62-Agent"] == "other")
        #expect(await eventually { old.closedWith.contains(ACPRemoteCloseCode.normal) })
        #expect(setup.answers == ["New."])
    }

    @Test func aTargetThatChangesDuringTheSynchronizationBeforeTheConnectionIsNeverUsed() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let settings = setup.settings
        let id = setup.agentID
        setup.panel.attachSyncRuns(
            SyncReportFeed().stream(),
            syncPending: {
                try? await settings.updateRemoteAgent(
                    id, name: "Server Agent", address: panelRemoteAddress, agentID: "other")
                return .ready
            })
        setup.connector.serve(ScriptedACPAgent([[.text("Old.")]]))
        setup.connector.serve(ScriptedACPAgent([[.text("New.")]]))
        setup.panel.selectBackend(.remote(id))
        #expect(await setup.ask("Hi"))
        #expect(setup.connector.requests.last?.headers["X-Note62-Agent"] == "other")
        #expect(setup.answers == ["New."])
    }

    @Test func anUnsavedEditorChangeThatSendWritesMakesTheConnectionAgainWithoutWaitingForTheWatcher() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        let syncs = CallCounter()
        setup.panel.attachSyncRuns(
            feed.stream(),
            syncPending: {
                syncs.add()
                feed.publish(SyncPull(paths: [], uploaded: ["Garden.md"]))
                return .ready
            })
        setup.connector.serve(ScriptedACPAgent([[.text("First.")]]))
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote != nil })
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        let note = try #require(setup.session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("\nTyped just now\n", in: note)
        #expect(note.isDirty)
        // Sent at once: the write is made by the send itself, and nothing has told the panel about it.
        setup.connector.serve(ScriptedACPAgent([[.text("Second.")]]))
        #expect(await setup.ask("Two"))
        #expect(setup.connector.requests.count == 2)
        #expect(setup.answers == ["First.", "Second."])
    }

    @Test func withoutALocalEditTheConnectionIsKeptAndNothingIsSynchronized() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let syncs = CallCounter()
        setup.panel.attachSyncRuns(
            SyncReportFeed().stream(),
            syncPending: {
                syncs.add()
                return .ready
            })
        setup.connector.serve(ScriptedACPAgent([[.text("First.")], [.text("Second.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        #expect(await setup.ask("Two"))
        #expect(setup.connector.requests.count == 1)
        #expect(syncs.count == 1)
    }

    @Test func aLocalChangeDuringARemoteTurnIsNotTheAgents() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.connector.serve(ScriptedACPAgent([[.text("Working"), .hang]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Work"
        setup.panel.send()
        #expect(await eventually { setup.panel.acp.run != nil && setup.panel.isRunning })
        try setup.folder.write("Mine.md", "# Mine\n")
        try await Task.sleep(for: .milliseconds(600))
        #expect(setup.changedPaths.isEmpty)
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
    }

    @Test func thePathsOfTheServerBecomePathsOfTheVault() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let server = "/srv/copy-1/Garden.md"
        let agent = ScriptedACPAgent([
            [
                .toolCall(
                    id: "t1", title: "Read \(server)", kind: "read", status: "in_progress",
                    rawInput: ["file_path": .string(server)]),
                .toolUpdate(id: "t1", status: "completed", text: "Read \(server)"),
            ]
        ])
        setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Look"))
        let cards = setup.panel.entries.compactMap { entry -> AgentToolCard? in
            if case .toolCall(let card) = entry.kind { card } else { nil }
        }
        let card = try #require(cards.first)
        #expect(card.title == "Read Garden.md")
    }

    @Test func aFailedPromptEndsTheWindowOfTheChangesAfterTheSettlingRuns() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        setup.panel.attachSyncRuns(feed.stream())
        setup.connector.serve(ScriptedACPAgent([[.fail(code: -32000, message: "no")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        feed.publish(SyncPull(paths: ["A.md"]))
        #expect(await eventually { setup.changedPaths == [["A.md"]] })
        feed.publish(SyncPull(paths: ["B.md"]))
        #expect(await eventually { setup.changedPaths == [["A.md", "B.md"]] })
        feed.publish(SyncPull(paths: ["Elsewhere.md"]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.changedPaths == [["A.md", "B.md"]])
    }
}

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    var events: [String] { lock.withLock { seen } }
    func note(_ event: String) { lock.withLock { seen.append(event) } }
}

@Suite struct RemotePathMapperTests {
    private let root = URL(fileURLWithPath: "/Users/me/Vault")

    @Test func learnsTheServerDirectoryFromANoteThatExistsInTheVault() {
        var mapper = RemotePathMapper()
        let call = ACPToolCall.sample(
            title: "Read /srv/wc/Notes/a.md", location: "/srv/wc/Notes/a.md")
        let mapped = mapper.map(call, vaultRoot: root) { $0 == "Notes/a.md" }
        #expect(mapper.serverRoot == "/srv/wc")
        #expect(mapped.locations?.first?.path == "/Users/me/Vault/Notes/a.md")
        #expect(mapped.title == "Read /Users/me/Vault/Notes/a.md")
    }

    @Test func leavesAPathAloneThatNamesNothingOfTheVault() {
        var mapper = RemotePathMapper()
        let call = ACPToolCall.sample(title: "Read /etc/hosts", location: "/etc/hosts")
        let mapped = mapper.map(call, vaultRoot: root) { _ in false }
        #expect(mapper.serverRoot == nil)
        #expect(mapped == call)
    }
}

extension ACPToolCall {
    fileprivate static func sample(title: String, location: String) -> ACPToolCall {
        let value: JSONValue = [
            "toolCallId": "t", "title": .string(title), "locations": [["path": .string(location)]],
        ]
        return ACPToolCall(value)!
    }
}

@Suite struct SyncReadinessTests {
    @Test func onlyAFailureOfTheNoteTheAgentIsToldAboutStopsTheStart() {
        #expect(SyncReadiness.ready.allows(note: "A.md"))
        #expect(!SyncReadiness.failed.allows(note: nil))
        #expect(SyncReadiness.failedFiles(["B.md"]).allows(note: "A.md"))
        #expect(SyncReadiness.failedFiles(["B.md"]).allows(note: nil))
        #expect(!SyncReadiness.failedFiles(["A.md"]).allows(note: "A.md"))
    }
}

/// A synchronization that waits until the test lets it go (the first `blocking` calls wait, later ones return at once).
private final class SyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var blockingLeft: Int
    private let result: SyncReadiness

    init(result: SyncReadiness, blocking: Int = .max) {
        self.result = result
        blockingLeft = blocking
    }

    var waiting: Bool { lock.withLock { !continuations.isEmpty } }

    func wait() async -> SyncReadiness {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let block = lock.withLock { () -> Bool in
                guard blockingLeft > 0 else { return false }
                blockingLeft -= 1
                continuations.append(continuation)
                return true
            }
            if !block { continuation.resume() }
        }
        return result
    }

    func release() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { continuations = [] }
            return continuations
        }
        for continuation in all { continuation.resume() }
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

private final class Outcomes: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SyncReadiness]
    init(_ items: [SyncReadiness]) { self.items = items }
    func next() -> SyncReadiness { lock.withLock { items.isEmpty ? .ready : items.removeFirst() } }
}
