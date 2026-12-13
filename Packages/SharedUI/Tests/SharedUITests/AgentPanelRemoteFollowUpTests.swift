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
