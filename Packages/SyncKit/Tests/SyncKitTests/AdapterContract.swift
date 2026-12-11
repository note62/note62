import Foundation
import Testing

@testable import SyncKit

/// Behavior every ``SyncAdapter`` must have; run against the in-memory adapter and against WebDAV (in process and
/// on real servers). `adapter` points at an empty root.
func runAdapterContract(_ adapter: any SyncAdapter, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let capabilities = adapter.capabilities
    let location = sourceLocation
    #expect(try await adapter.list(since: nil).entries.isEmpty, sourceLocation: location)
    #expect(try await adapter.stat("nothing.md") == nil, sourceLocation: location)
    await #expect(throws: SyncAdapterError.self, sourceLocation: location) { try await adapter.read("nothing.md") }

    // Create, with folders created on the way and names that are hard for URLs.
    let names = ["Notes/Deep/plain.md", "Notes/with space & plus+hash#percent%.md", "Složka/Příliš žluťoučký kůň.md"]
    var versions: [String: String] = [:]
    for name in names {
        let written = try await adapter.write(name, data: Data("content of \(name)".utf8), condition: .createOnly)
        #expect(written.path == name, sourceLocation: location)
        versions[name] = written.version
    }
    let listed = try await adapter.list(since: nil)
    #expect(listed.isComplete, sourceLocation: location)
    #expect(listed.entries.map(\.path) == names.sorted(), sourceLocation: location)
    for name in names {
        let stat = try #require(try await adapter.stat(name), sourceLocation: location)
        #expect(stat.size == Int64("content of \(name)".utf8.count), sourceLocation: location)
        let file = try await adapter.read(name)
        #expect(file.data == Data("content of \(name)".utf8), sourceLocation: location)
        #expect(RemoteVersion.same(file.info.version, stat.version), sourceLocation: location)
        #expect(RemoteVersion.same(stat.version, versions[name] ?? ""), sourceLocation: location)
    }

    // Conditions (only where the adapter promises them).
    let target = "Notes/Deep/plain.md"
    if capabilities.contains(.conditionalWrite) {
        await #expect(throws: SyncAdapterError.preconditionFailed(target), sourceLocation: location) {
            try await adapter.write(target, data: Data("again".utf8), condition: .createOnly)
        }
        await #expect(throws: SyncAdapterError.preconditionFailed(target), sourceLocation: location) {
            try await adapter.write(target, data: Data("x".utf8), condition: .matches(version: "\"no-such-version\""))
        }
        #expect(try await adapter.read(target).data == Data("content of \(target)".utf8), sourceLocation: location)
    }
    let first = try #require(try await adapter.stat(target), sourceLocation: location)
    let updated = try await adapter.write(
        target, data: Data("changed".utf8), condition: .matches(version: first.version))
    #expect(try await adapter.read(target).data == Data("changed".utf8), sourceLocation: location)
    #expect(
        RemoteVersion.same(try #require(try await adapter.stat(target)).version, updated.version),
        sourceLocation: location)

    // Move: without overwriting, creating the folder of the destination.
    let moved = try await adapter.move(from: target, to: "Archive/2026/moved.md")
    #expect(moved.path == "Archive/2026/moved.md", sourceLocation: location)
    #expect(try await adapter.stat(target) == nil, sourceLocation: location)
    #expect(try await adapter.read("Archive/2026/moved.md").data == Data("changed".utf8), sourceLocation: location)
    await #expect(throws: SyncAdapterError.alreadyExists(names[1]), sourceLocation: location) {
        try await adapter.move(from: "Archive/2026/moved.md", to: names[1])
    }
    await #expect(throws: SyncAdapterError.self, sourceLocation: location) {
        try await adapter.move(from: "missing.md", to: "elsewhere.md")
    }

    // Delete: with the version, and a missing file is not an error.
    let current = try #require(try await adapter.stat("Archive/2026/moved.md"), sourceLocation: location)
    try await adapter.delete("Archive/2026/moved.md", ifVersion: current.version)
    #expect(try await adapter.stat("Archive/2026/moved.md") == nil, sourceLocation: location)
    try await adapter.delete("Archive/2026/moved.md", ifVersion: nil)
    if capabilities.contains(.conditionalWrite) {
        await #expect(throws: SyncAdapterError.preconditionFailed(names[1]), sourceLocation: location) {
            try await adapter.delete(names[1], ifVersion: "\"no-such-version\"")
        }
        #expect(try await adapter.stat(names[1]) != nil, sourceLocation: location)
    }
    #expect(
        try await adapter.list(since: nil).entries.map(\.path) == [names[1], names[2]].sorted(),
        sourceLocation: location)
}
