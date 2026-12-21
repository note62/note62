import Foundation

/// Wraps any ``SyncAdapter`` (for example the WebDAV one) with the failure and interleaving hooks of
/// ``AdapterHooks``, so the same failure scenarios run against real transports.
public struct FaultInjectingAdapter: SyncAdapter {
    private let base: any SyncAdapter
    public let hooks: AdapterHooks

    public init(_ base: any SyncAdapter, hooks: AdapterHooks = AdapterHooks()) {
        self.base = base
        self.hooks = hooks
    }

    public var identifier: String { base.identifier }
    public var capabilities: SyncCapabilities { base.capabilities }

    public func listingProblems() async -> [ListingIssue] { await base.listingProblems() }

    public func removeUnaddressableName(_ issue: ListingIssue) async throws {
        try await run("removeUnaddressableName", issue.name) { try await base.removeUnaddressableName(issue) }
    }

    private func run<T: Sendable>(
        _ operation: String, _ path: String, _ body: @Sendable () async throws -> T
    ) async throws -> T {
        await hooks.runInterleave(operation, path)
        let fault = hooks.faultFor(operation, path)
        if fault == .networkBefore { throw SyncAdapterError.network("injected: \(operation) \(path)") }
        let result = try await body()
        if fault == .networkAfter { throw SyncAdapterError.network("injected after: \(operation) \(path)") }
        return result
    }

    public func list(since token: String?) async throws -> RemoteListing {
        try await run("list", "") { try await base.list(since: token) }
    }

    public func stat(_ path: String) async throws -> RemoteFileInfo? {
        try await run("stat", path) { try await base.stat(path) }
    }

    public func read(_ path: String) async throws -> RemoteFile {
        try await run("read", path) { try await base.read(path) }
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await run("write", path) { try await base.write(path, data: data, condition: condition) }
    }

    public func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await run("move", source) { try await base.move(from: source, to: destination) }
    }

    public func delete(_ path: String, ifVersion version: String?) async throws {
        try await run("delete", path) { try await base.delete(path, ifVersion: version) }
    }

    public func createFolder(_ path: String) async throws {
        try await run("createFolder", path) { try await base.createFolder(path) }
    }

    @discardableResult
    public func deleteFolder(_ path: String) async throws -> Bool {
        try await run("deleteFolder", path) { try await base.deleteFolder(path) }
    }
}
