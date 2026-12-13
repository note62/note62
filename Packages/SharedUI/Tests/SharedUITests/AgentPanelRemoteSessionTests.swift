import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// A connection that drops, the conversation that goes on, and what the agent changed on the server.
@MainActor
@Suite struct AgentPanelRemoteSessionTests {
    private func started(
        _ setup: RemoteSetup, _ first: ScriptedACPAgent, loadable: Bool = false
    ) async throws -> PanelServerSocket {
        let socket = setup.connector.serve(first)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("First question"))
        return socket
    }

    // MARK: The connection drops

    @Test func aDroppedConnectionKeepsTheConversationAndTheNextMessageHandsItToANewSession() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let first = ScriptedACPAgent([[.text("First answer.")]])
        let socket = try await started(setup, first)
        socket.serverDrop()
        #expect(await eventually { setup.failures == [.remoteLink(.sessionEnded)] })
        #expect(await eventually { setup.panel.remoteConnection.status == .disconnected(.connectionLost) })
        // The conversation is still there, and nothing connects by itself.
        #expect(setup.answers == ["First answer."])
        #expect(setup.connector.requests.count == 1)

        let second = ScriptedACPAgent([[.text("Second answer.")]])
        setup.connector.serve(second)
        #expect(await setup.ask("Second question"))
        #expect(setup.answers == ["First answer.", "Second answer."])
        #expect(setup.connector.requests.count == 2)
        #expect(await eventually { setup.panel.remoteConnection.status == .connected })
        // The agent cannot load the old session, so it gets the conversation as context with the new message.
        let texts = promptTexts(second)
        let context = try #require(texts.first)
        #expect(context.contains("User: First question"))
        #expect(context.contains("Assistant: First answer."))
        #expect(texts.contains("Second question"))
        #expect(setup.failures == [.remoteLink(.sessionEnded)])
    }

    @Test func anAgentThatCanLoadTheSessionTakesItUpAndGetsNoCopyOfTheConversation() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let socket = try await started(setup, ScriptedACPAgent([[.text("First answer.")]]))
        socket.serverClose(code: 1_001)
        #expect(await eventually { setup.failures == [.remoteLink(.sessionEnded)] })
        let second = ScriptedACPAgent([[.text("Second answer.")]], loadableSessions: ["scripted-1"])
        setup.connector.serve(second)
        #expect(await setup.ask("Second question"))
        #expect(second.outcomes.contains("load:scripted-1"))
        #expect(!second.messages.contains { $0["method"]?.stringValue == "session/new" })
        let texts = promptTexts(second)
        #expect(texts == ["Second question"])
        #expect(setup.answers == ["First answer.", "Second answer."])
    }

    @Test func aConnectionThatBreaksInTheMiddleOfATurnEndsItAndNamesTheLoss() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let socket = setup.connector.serve(ScriptedACPAgent([[.text("Thinking "), .pause(.seconds(60))]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Question"
        setup.panel.send()
        #expect(await eventually { setup.answers == ["Thinking "] })
        socket.serverDrop()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.failures == [.remoteLink(.sessionEnded)])
        // The message that was not answered is part of what the next session gets.
        setup.connector.serve(ScriptedACPAgent([[.text("Now.")]]))
        #expect(await setup.ask("Try again"))
        #expect(setup.answers.last == "Now.")
    }

    @Test func theConversationThatIsHandedOnIsCheckedAgainstTheRulesOfNow() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let socket = try await started(setup, ScriptedACPAgent([[.text("Notes of Secret/Plan.md.")]]))
        socket.serverDrop()
        #expect(await eventually { setup.failures == [.remoteLink(.sessionEnded)] })
        // A folder is excluded meanwhile: what was said may quote it, so the conversation ends and nothing goes out.
        _ = setup.settings.addExcludedFolder("Secret")
        let second = ScriptedACPAgent([[.text("Fresh.")]])
        setup.connector.serve(second)
        #expect(await setup.ask("Next question"))
        let texts = promptTexts(second)
        #expect(texts == ["Next question"])
        #expect(!texts.contains { $0.contains("First question") })
        #expect(setup.panel.entries.contains { if case .notice(.foldersChanged) = $0.kind { true } else { false } })
    }

    @Test func aConversationThatEndedLocallyLeavesNothingConnected() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let socket = try await started(setup, ScriptedACPAgent([[.text("First answer.")]]))
        setup.panel.newConversation()
        #expect(await eventually { socket.closedWith.contains(ACPRemoteCloseCode.normal) })
        #expect(await eventually { setup.panel.remoteConnection.status == .idle })
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.connector.requests.count == 1)
    }

    // MARK: The history

    @Test func aConversationWithARemoteAgentIsOpenedAgainFromTheHistoryWithThatAgent() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        _ = try await started(setup, ScriptedACPAgent([[.text("First answer.")]]))
        setup.panel.newConversation()
        let other = AgentPanelModel(
            session: setup.session, settings: setup.settings, isSandboxed: false, historyDirectory: setup.history)
        defer { other.shutdown() }
        #expect(
            await eventuallyQuery {
                await other.refreshHistory()
                return !other.historyItems.isEmpty
            })
        #expect(other.openConversation(try #require(other.historyItems.first?.id)) == .opened)
        #expect(other.backend == .remote(setup.agentID))
        #expect(other.currentAgentName == "Server Agent")
        #expect(other.entries.contains { if case .assistant("First answer.") = $0.kind { true } else { false } })
    }

    // MARK: The rules change

    @Test func aChangeOfThePermissionLevelEndsTheConnectionBecauseTheServerWouldNotLearnOfIt() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setPermission(.drafts)
        let socket = try await started(setup, ScriptedACPAgent([[.text("First answer.")]]))
        // `drafts` and `write` both allow proposals: only the rules the server was told tell them apart.
        setup.settings.setPermission(.write)
        setup.panel.applySettings()
        #expect(setup.panel.entries.contains { if case .notice(.permissionChanged) = $0.kind { true } else { false } })
        #expect(await eventually { socket.closedWith.contains(ACPRemoteCloseCode.normal) })
        let second = ScriptedACPAgent([[.text("Second answer.")]])
        let next = setup.connector.serve(second)
        #expect(await setup.ask("Again"))
        #expect(next.configuration?["permission"]?.stringValue == "write")
    }

    @Test func aChangeOfThePermissionWhileTheAgentStartsMakesTheConnectionAgain() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setPermission(.drafts)
        let stale = ScriptedACPAgent([[.text("Old rules.")]])
        let fresh = ScriptedACPAgent([[.text("New rules.")]])
        let settings = setup.settings
        setup.connector.serve(stale)
        let next = setup.connector.serve(fresh)
        setup.connector.onFirstConnect { await MainActor.run { settings.setPermission(.write) } }
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        #expect(setup.connector.requests.count == 2)
        #expect(setup.answers == ["New rules."])
        #expect(next.configuration?["permission"]?.stringValue == "write")
        #expect(!promptTexts(stale).contains("Hi"))
    }

    // MARK: What the agent changed on the server

    @Test func aFailedStartDoesNotBlameTheAgentForWhatTheSynchronizationBringsLater() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        setup.panel.attachSyncRuns(feed.stream())
        setup.connector.answer { $0.reject(status: 401) }
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        feed.publish(SyncPull(paths: ["Garden.md"]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.changedPaths.isEmpty)
    }

    @Test func whatTheServerChangedComesAsACardWhenTheSynchronizationBringsItIntoTheVault() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        var asked = 0
        setup.panel.attachSyncRuns(feed.stream(), requestSync: { asked += 1 })
        _ = setup.settings.addExcludedFolder("Secret")
        _ = try await started(setup, ScriptedACPAgent([[.text("I tidied up.")]]))
        // The turn is over: the changes come with the next runs, which are asked for.
        #expect(asked >= 1)
        #expect(setup.changedPaths.isEmpty)
        feed.publish(
            SyncPull(paths: ["Garden.md", "Secret/Plan.md", ".note62/index.db", "Notes/Idea.md.n62lock", "x.png"]))
        // What the agent is not allowed to see, and what is no note, is not shown as its work.
        #expect(await eventually { setup.changedPaths == [["Garden.md"]] })
        // The run after that is the last one that is taken, and it adds to the same card.
        feed.publish(SyncPull(paths: ["Garden.md", "Other.md"]))
        #expect(await eventually { setup.changedPaths == [["Garden.md", "Other.md"]] })
        // From then on the work of other devices is not blamed on the agent.
        feed.publish(SyncPull(paths: ["Elsewhere.md"]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.changedPaths == [["Garden.md", "Other.md"]])
    }

    @Test func aRunThatEndsEmptyAfterTheTurnStillLeavesRoomForTheNextOne() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        setup.panel.attachSyncRuns(feed.stream())
        _ = try await started(setup, ScriptedACPAgent([[.text("Done.")]]))
        // The run that was going when the turn ended may have looked at the server too early.
        feed.publish(SyncPull(paths: []))
        feed.publish(SyncPull(paths: ["Garden.md"]))
        #expect(await eventually { setup.changedPaths == [["Garden.md"]] })
    }

    @Test func theChangesOfARunDuringTheTurnAreTakenToo() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        setup.panel.attachSyncRuns(feed.stream())
        setup.connector.serve(ScriptedACPAgent([[.text("Working. "), .pause(.seconds(30))]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Tidy up"
        setup.panel.send()
        #expect(await eventually { setup.answers == ["Working. "] })
        feed.publish(SyncPull(paths: ["Garden.md"]))
        #expect(await eventually { setup.changedPaths == [["Garden.md"]] })
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
    }

    @Test func aLostConnectionStillLetsTheChangesOfTheTurnArrive() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        setup.panel.attachSyncRuns(feed.stream())
        let socket = try await started(setup, ScriptedACPAgent([[.text("Done.")]]))
        socket.serverDrop()
        #expect(await eventually { setup.failures == [.remoteLink(.sessionEnded)] })
        // The server puts the changes into the vault when the session ends, so they come after the connection broke.
        feed.publish(SyncPull(paths: ["Garden.md"]))
        #expect(await eventually { setup.changedPaths == [["Garden.md"]] })
    }

    @Test func aRunThatLostItsStateSaysThatMoreMayHaveChanged() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        setup.panel.attachSyncRuns(feed.stream())
        _ = try await started(setup, ScriptedACPAgent([[.text("Done.")]]))
        feed.publish(SyncPull(paths: [], wasReset: true))
        #expect(
            await eventually {
                setup.panel.entries.contains { if case .externalChanges(_, true) = $0.kind { true } else { false } }
            })
    }

    @Test func aLocalAgentOrNoAgentGetsNoCardFromTheSynchronization() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let feed = SyncReportFeed()
        setup.panel.attachSyncRuns(feed.stream())
        feed.publish(SyncPull(paths: ["Garden.md"]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.changedPaths.isEmpty)
        // A new conversation drops the listening too.
        let socket = setup.connector.serve(ScriptedACPAgent([[.text("Done.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        setup.panel.newConversation()
        feed.publish(SyncPull(paths: ["Garden.md"]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.changedPaths.isEmpty)
        withExtendedLifetime(socket) {}
    }
}
