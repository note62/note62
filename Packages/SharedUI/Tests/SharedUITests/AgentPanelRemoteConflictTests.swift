import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// What the panel shows when the server says a write of the remote agent ended in a conflict (docs/08): at once, not
/// with the synchronization. The server is a scripted socket in the process; nothing reaches the network.
@MainActor
@Suite struct AgentPanelRemoteConflictTests {
    private func conflicts(_ setup: RemoteSetup) -> [[AgentRemoteConflict]] {
        setup.panel.entries.compactMap { if case .remoteConflicts(let items) = $0.kind { items } else { nil } }
    }

    private func connected(excluding folder: String? = nil) async throws -> (RemoteSetup, PanelServerSocket) {
        let setup = try await RemoteSetup.make()
        // Before the conversation: a change of the excluded folders starts a new one.
        if let folder { _ = setup.settings.addExcludedFolder(folder) }
        let socket = setup.connector.serve(ScriptedACPAgent([[.text("Done.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Change it"))
        return (setup, socket)
    }

    @Test func aConflictOfTheServerIsAtOnceACardWithTheNameOfTheCopy() async throws {
        let (setup, socket) = try await connected()
        defer { setup.finish() }
        socket.push(#"{"copy":"Garden (konflikt claude 2026-12-14 1000).md","event":"conflict","path":"Garden.md"}"#)
        #expect(await eventually { !conflicts(setup).isEmpty })
        let copy = "Garden (konflikt claude 2026-12-14 1000).md"
        #expect(conflicts(setup) == [[AgentRemoteConflict(path: "Garden.md", copy: copy)]])
        // The card does not wait for a synchronization, and the event is not a message of the agent.
        #expect(setup.changedPaths.isEmpty)
        #expect(setup.failures.isEmpty)
    }

    @Test func conflictsOfOneTurnShareACardAndANoteIsNamedOnce() async throws {
        let (setup, socket) = try await connected()
        defer { setup.finish() }
        socket.push(#"{"event":"conflict","path":"Garden.md"}"#)
        socket.push(#"{"event":"conflict","path":"Garden.md"}"#)
        socket.push(#"{"copy":"Other (konflikt claude 2026-12-14 1000).md","event":"conflict","path":"Other.md"}"#)
        #expect(await eventually { conflicts(setup).first?.count == 2 })
        #expect(conflicts(setup).count == 1)
        #expect(conflicts(setup).first?.map(\.path) == ["Garden.md", "Other.md"])
        #expect(conflicts(setup).first?.first?.copy == nil)
        // Without `deleted` a missing copy is not taken for a deletion.
        #expect(conflicts(setup).first?.first?.deleted == false)
    }

    @Test func aNoteTheAgentMayNotSeeIsNotShown() async throws {
        let (setup, socket) = try await connected(excluding: "Secret")
        defer { setup.finish() }
        let hidden = "Secret/Plan (konflikt claude 2026-12-14 1000).md"
        socket.push(#"{"copy":"\#(hidden)","event":"conflict","path":"Secret/Plan.md"}"#)
        // The copy of an allowed note that lands in an excluded place is named without the copy.
        socket.push(#"{"copy":"Secret/Copy.md","event":"conflict","path":"Garden.md"}"#)
        #expect(await eventually { !conflicts(setup).isEmpty })
        #expect(conflicts(setup) == [[AgentRemoteConflict(path: "Garden.md", copy: nil)]])
    }

    @Test func aConflictCardIsNotKeptInTheHistoryOfTheConversation() async throws {
        let (setup, socket) = try await connected()
        defer { setup.finish() }
        socket.push(#"{"event":"conflict","path":"Garden.md"}"#)
        #expect(await eventually { !conflicts(setup).isEmpty })
        let card = try #require(
            setup.panel.entries.first { if case .remoteConflicts = $0.kind { true } else { false } })
        #expect(StoredEntry(card) == nil)
    }
}
