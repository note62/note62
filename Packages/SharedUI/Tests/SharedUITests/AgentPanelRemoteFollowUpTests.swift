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

    @Test func aFailedSynchronizationBetweenMessagesIsTriedAgainWithTheNextOne() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let outcomes = Outcomes([.ready, .failed, .ready])
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { outcomes.next() })
        setup.connector.serve(ScriptedACPAgent([[.text("First.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        setup.panel.noteVaultChange()
        #expect(await setup.ask("Two"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        // The copy is still not known to be the vault: the next message synchronizes and connects with a fresh one.
        setup.connector.serve(ScriptedACPAgent([[.text("Second.")]]))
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
        // The watcher reports the write the send made as a change too, so one more connection may follow it.
        let second = ScriptedACPAgent([[.text("Second.")]])
        setup.connector.serve(second)
        setup.connector.serve(ScriptedACPAgent([[.text("Second.")]]))
        #expect(await setup.ask("Two"))
        #expect(setup.connector.requests.count >= 2)
        #expect(setup.answers == ["First.", "Second."])
    }

    @Test func sendingAgainGoesTheSameWayAsANewMessage() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let outcomes = Outcomes([.failed, .ready])
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { outcomes.next() })
        setup.connector.serve(ScriptedACPAgent([[.text("Retried.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Look"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        let failureID = try #require(setup.panel.entries.last?.id)
        #expect(setup.panel.canRetry(failure: failureID))
        #expect(setup.connector.requests.isEmpty)
        // The retry synchronizes first, like any message, and only then connects.
        setup.panel.retryLastMessage()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.connector.requests.count == 1)
        #expect(setup.answers == ["Retried."])
        #expect(setup.failures.isEmpty)
    }

    @Test func sendingAgainIsNotOfferedOnceTheTargetChangedAndTheNextMessageGoesToTheNewOne() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failed })
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Look"))
        let failureID = try #require(setup.panel.entries.last?.id)
        #expect(setup.panel.canRetry(failure: failureID))
        try await setup.settings.updateRemoteAgent(
            setup.agentID, name: "Server Agent", address: panelRemoteAddress, agentID: "other")
        setup.panel.applySettings()
        #expect(!setup.panel.canRetry(failure: failureID))
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .ready })
        setup.connector.serve(ScriptedACPAgent([[.text("New.")]]))
        #expect(await setup.ask("Look again"))
        #expect(setup.connector.requests.last?.headers["X-Note62-Agent"] == "other")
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

// MARK: Where a message may go: the table of the sources of a change and the phases of a connection

enum ChangeSource: CaseIterable {
    case watcher, download, upload
}

enum ConnectionPhase: CaseIterable {
    case beforeConnect, duringConnect, duringInitialize, betweenMessages, duringTurn
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func take() -> Bool {
        lock.withLock {
            defer { fired = true }; return !fired
        }
    }
}

@MainActor
@Suite struct RemoteFreshnessMatrixTests {
    private func settle() async { for _ in 0..<30 { await Task.yield() } }

    private func change(_ source: ChangeSource, _ panel: AgentPanelModel, _ feed: SyncReportFeed) async {
        switch source {
        case .watcher: panel.noteVaultChange()
        case .download: feed.publish(SyncPull(paths: ["Garden.md"]))
        case .upload: feed.publish(SyncPull(paths: [], uploaded: ["Garden.md"]))
        }
        await settle()
    }

    @Test(arguments: ChangeSource.allCases, ConnectionPhase.allCases)
    func aMessageNeverGoesToACopyThatLacksAChange(source: ChangeSource, phase: ConnectionPhase) async throws {
        let feed = SyncReportFeed()
        let box = PanelBox()
        let setup = try await RemoteSetup.make(mcpServers: { _ in
            if phase == .duringInitialize, box.once.take(), let panel = box.panel {
                switch source {
                case .watcher: panel.noteVaultChange()
                case .download: feed.publish(SyncPull(paths: ["Garden.md"]))
                case .upload: feed.publish(SyncPull(paths: [], uploaded: ["Garden.md"]))
                }
            }
            return []
        })
        defer { setup.finish() }
        box.panel = setup.panel
        let panel = setup.panel
        let turnHangs = phase == .duringTurn
        let agents = [
            ScriptedACPAgent([turnHangs ? [.text("A1"), .hang] : [.text("A1")]]),
            ScriptedACPAgent([[.text("A2")]]), ScriptedACPAgent([[.text("A3")]]),
        ]
        for agent in agents { setup.connector.serve(agent) }
        let once = Once()
        panel.attachSyncRuns(
            feed.stream(),
            syncPending: {
                if phase == .beforeConnect, once.take() { await self.change(source, panel, feed) }
                return .ready
            })
        if phase == .duringConnect {
            setup.connector.onFirstConnect { await self.change(source, panel, feed) }
        }
        panel.selectBackend(.remote(setup.agentID))
        // What a report of the connection's own synchronization says is in the copy the server makes next.
        let inCopy = phase == .beforeConnect && source != .watcher
        switch phase {
        case .beforeConnect, .duringConnect, .duringInitialize:
            #expect(await setup.ask("One"))
            #expect(setup.connector.requests.count == (inCopy ? 1 : 2))
            #expect(promptTexts(agents[0]).isEmpty == !inCopy)
        case .betweenMessages:
            #expect(await setup.ask("One"))
            await change(source, panel, feed)
            #expect(await setup.ask("Two"))
            #expect(setup.connector.requests.count == 2)
            #expect(promptTexts(agents[0]).filter { $0 == "Two" }.isEmpty)
        case .duringTurn:
            panel.draft = "One"
            panel.send()
            #expect(await eventually { panel.isRunning && panel.acp.run != nil })
            await change(source, panel, feed)
            panel.cancel()
            #expect(await eventually { !panel.isRunning })
            #expect(await setup.ask("Two"))
            #expect(setup.connector.requests.count == 2)
            #expect(promptTexts(agents[0]).filter { $0 == "Two" }.isEmpty)
        }
        // Nothing changed since: the connection that was made last is kept.
        let before = setup.connector.requests.count
        #expect(await setup.ask("Again"))
        #expect(setup.connector.requests.count == before)
    }
}

@MainActor
private final class PanelBox {
    var panel: AgentPanelModel?
    let once = Once()
}

// MARK: What a message attaches: the context changes between messages

enum NotSyncedReason: CaseIterable {
    case failed, collision, skipped, deferred, conflict

    /// What a synchronization that leaves `path` off the server for this reason reports.
    func report(_ path: String) -> SyncReport {
        var report = SyncReport()
        switch self {
        case .failed: report.failed = [SyncReport.Failure(path: path, message: "x")]
        case .collision: report.collisions = [[path, path.lowercased()]]
        case .skipped: report.skipped = [path]
        case .deferred: report.deferred = [path]
        case .conflict: report.conflicts = [SyncReport.Conflict(path: path, copyPath: path + " (conflict)")]
        }
        return report
    }
}

enum AttachedKind: CaseIterable {
    case currentNote, selection, mentionedNote

    func context(_ path: String) -> AgentContext {
        switch self {
        case .currentNote: AgentContext(currentNote: path)
        case .selection: AgentContext(selection: AgentContext.Selection(path: path, text: "x"))
        case .mentionedNote: AgentContext(attachedNotes: [path])
        }
    }
}

@MainActor
@Suite struct RemoteAttachedContextTests {
    @Test(arguments: NotSyncedReason.allCases, AttachedKind.allCases)
    func aNoteThatIsNotOnTheServerIsNeverAttachedToAMessage(reason: NotSyncedReason, kind: AttachedKind) async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let left = SyncReadiness.unsynchronized(in: [reason.report("Secret/Plan.md")])
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failedFiles(left) })
        setup.connector.serve(ScriptedACPAgent([[.text("About A.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        // A message about a note that is on the server goes through.
        #expect(await setup.ask("A"))
        #expect(setup.answers == ["About A."])
        // The connection is current (nothing changed), and what is attached now is checked against what it knows.
        #expect(setup.panel.acp.remote.freshness.isCurrent)
        #expect(blocks(setup.panel, kind.context("Secret/Plan.md")))
        #expect(!blocks(setup.panel, kind.context("Garden.md")))
        #expect(!blocks(setup.panel, AgentContext()))
    }

    @Test func switchingToANoteThatIsNotOnTheServerBlocksTheNextMessageAndRetryAsWell() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failedFiles(["Secret/Plan.md"]) })
        setup.connector.serve(ScriptedACPAgent([[.text("About Garden.")], [.text("About Garden again.")]]))
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote?.path == "Garden.md" })
        setup.panel.refreshContext()
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        // The person switches to the other note without touching a file.
        setup.session.open("Secret/Plan.md")
        #expect(await eventually { setup.session.openNote?.path == "Secret/Plan.md" })
        setup.panel.refreshContext()
        #expect(await setup.ask("Two"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.connector.requests.count == 1)
        let failureID = try #require(setup.panel.entries.last?.id)
        #expect(setup.panel.canRetry(failure: failureID))
        setup.panel.retryLastMessage()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.answers == ["About Garden."])
        // Back on the note that is there: the same connection answers.
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote?.path == "Garden.md" })
        setup.panel.refreshContext()
        #expect(await setup.ask("Three"))
        #expect(setup.answers.last == "About Garden again.")
        #expect(setup.connector.requests.count == 1)
    }

    private func blocks(_ panel: AgentPanelModel, _ context: AgentContext) -> Bool {
        do {
            try panel.checkContextIsOnServer(context)
            return false
        } catch {
            return true
        }
    }
}
