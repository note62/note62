import Foundation
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

private extension Env {
    var state: VaultState { VaultState(directory: base.appendingPathComponent("index-state", isDirectory: true)) }
}

/// The history of agent writes is a copy of notes outside the app (docs/13, docs/16): when a note is locked (or
/// its folder is protected) the readable versions of it are removed from the history, live and at the start.
struct LockedHistoryCleaningTests {
    private static let container = Data("N62LOCK 1\n{}\nAAAA\n".utf8)

    private func waitUntil(_ done: () async throws -> Bool) async throws {
        for _ in 0..<100 where try await !done() { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func theAppearanceOfTheEncryptedFileRemovesTheVersionsOfThatNoteOnly() async throws {
        let env = try await Env()
        let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
        _ = try await history.preserve(path: "Tajná.md", data: Data("plain".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Sub/Tajná.md", data: Data("same name".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Plán.md", data: Data("plan".utf8), tool: "edit_note")
        try Self.container.write(to: env.root.appendingPathComponent("Tajná.md.n62lock"))
        let (input, continuation) = AsyncStream<[VaultChange]>.makeStream()
        var output = env.server.services[0].forgettingLockedNotes(in: input).makeAsyncIterator()

        continuation.yield([.changed("Tajná.md.n62lock")])
        _ = await output.next()
        try await waitUntil { try await history.paths() == ["Plán.md", "Sub/Tajná.md"] }
        #expect(try await history.paths() == ["Plán.md", "Sub/Tajná.md"])
        continuation.finish()
    }

    @Test func theNameOfTheNoteIsComparedWithoutRegardToCase() async throws {
        let env = try await Env()
        let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
        _ = try await history.preserve(path: "Tajná.md", data: Data("plain".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Plán.md", data: Data("plan".utf8), tool: "edit_note")
        let (input, continuation) = AsyncStream<[VaultChange]>.makeStream()
        var output = env.server.services[0].forgettingLockedNotes(in: input).makeAsyncIterator()

        continuation.yield([.changed("TAJNÁ.md.N62LOCK")])
        _ = await output.next()
        try await waitUntil { try await history.paths() == ["Plán.md"] }
        #expect(try await history.paths() == ["Plán.md"])
        continuation.finish()
    }

    @Test func aProtectedFolderEmptiesTheHistoryOfEverythingInItAtStart() async throws {
        let env = try await Env()
        let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
        _ = try await history.preserve(path: "Private/a.md", data: Data("a".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Private/Deep/b.md", data: Data("b".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Public/c.md", data: Data("c".utf8), tool: "edit_note")
        let markers = env.root.appendingPathComponent(".note62/locked-folders")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try Data(#"{"version":1,"path":"Private"}"#.utf8).write(
            to: markers.appendingPathComponent("0123456789abcdef.json"))

        await env.server.services[0].forgetLockedNotesAtStart()
        #expect(try await history.paths() == ["Public/c.md"])
    }

    @Test func aMarkerThatArrivesWhileTheServerRunsCleansTheHistoryOnTheNextBatch() async throws {
        let env = try await Env()
        let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
        _ = try await history.preserve(path: "Private/a.md", data: Data("a".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Public/c.md", data: Data("c".utf8), tool: "edit_note")
        let service = env.server.services[0]
        await service.cleaner.setWork { await service.forgetLockedNotesAtStart() }
        let (input, continuation) = AsyncStream<[VaultChange]>.makeStream()
        var output = service.forgettingLockedNotes(in: input).makeAsyncIterator()
        // The first batch only takes note of the markers there are.
        continuation.yield([.changed("Public/c.md")])
        _ = await output.next()
        #expect(try await history.paths() == ["Private/a.md", "Public/c.md"])

        // The marker comes with a synchronization (the watcher never reports `.note62`); the next batch notices it.
        let markers = env.root.appendingPathComponent(".note62/locked-folders")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try Data(#"{"version":1,"path":"Private"}"#.utf8).write(
            to: markers.appendingPathComponent("0123456789abcdef.json"))
        continuation.yield([.changed("Public/c.md")])
        _ = await output.next()
        try await waitUntil { try await history.paths() == ["Public/c.md"] }
        #expect(try await history.paths() == ["Public/c.md"])
        continuation.finish()
    }

    @Test func aNoteThatIsNotLockedKeepsItsVersionsWhenNothingChanged() async throws {
        let env = try await Env()
        let history = AgentHistory(state: env.state, maxBytes: 10_000_000)
        _ = try await history.preserve(path: "Plán.md", data: Data("plan".utf8), tool: "edit_note")
        _ = try await history.preserve(path: "Tajná.md", data: Data("plain".utf8), tool: "edit_note")
        // A look-alike of a locked file does not lock anything: it is another note.
        try Self.container.write(to: env.root.appendingPathComponent("Tajná.md.n62lock.bak"))
        await env.server.services[0].forgetLockedNotesAtStart()
        #expect(try await history.paths() == ["Plán.md", "Tajná.md"])
    }
}
