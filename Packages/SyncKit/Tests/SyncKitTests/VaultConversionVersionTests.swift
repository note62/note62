import Foundation
import Testing

@testable import SyncKit

/// Cleaning up a new place whose versions prove nothing (weak or equal ETags, `isRacy`): only objects whose content is
/// verified ours are removed (issue #631).
@Suite struct VaultConversionVersionTests {
    private let options = SyncOptions(deviceName: "Mac", timeZone: TimeZone(identifier: "UTC") ?? .gmt)

    private func vault(_ clock: TestClock) async -> InMemoryLocalStore {
        let local = InMemoryLocalStore(clock: clock)
        await local.put("Projekty/Plán.md", "# Plán\n")
        await local.put("Deník/2026-12-13.md", "Dnes\n")
        await local.put("Přílohy/obrázek.png", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF]))
        await local.put("Úvod.md", "Ahoj\n")
        return local
    }

    /// A store whose versions mean nothing (weak or equal ETags): every write answers with the same version and marks
    /// it racy, and a delete ignores the version.
    private struct UnreliableVersions: SyncAdapter {
        let base: any SyncAdapter
        var identifier: String { base.identifier }
        var capabilities: SyncCapabilities { base.capabilities }
        private func weak(_ info: RemoteFileInfo) -> RemoteFileInfo {
            RemoteFileInfo(path: info.path, version: "W/same", size: info.size, isRacy: true)
        }
        func list(since token: String?) async throws -> RemoteListing {
            var listing = try await base.list(since: token)
            listing.entries = listing.entries.map(weak)
            return listing
        }
        func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path).map(weak) }
        func read(_ path: String) async throws -> RemoteFile { try await base.read(path) }
        func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
            weak(try await base.write(path, data: data, condition: condition))
        }
        func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
            weak(try await base.move(from: source, to: destination))
        }
        func delete(_ path: String, ifVersion version: String?) async throws {
            try await base.delete(path, ifVersion: nil)
        }
        func listingProblems() async -> [ListingIssue] { await base.listingProblems() }
        func removeUnaddressableName(_ issue: ListingIssue) async throws {
            try await base.removeUnaddressableName(issue)
        }
    }

    @Test func aRacyWriteIsRemovedOnlyAfterItsContentIsVerifiedAndAForeignReplacementStays() async throws {
        let server = InMemoryRemoteServer()
        let place = ConversionPlace(UnreliableVersions(base: InMemorySyncAdapter(server: server)))
        _ = try await VaultConversion.transfer(
            local: await vault(TestClock()), destination: PlaintextGuardAdapter(place.adapter), options: options,
            storage: InMemoryStateStorage())
        // Somebody replaces one of the files by another of the same size; the version says nothing.
        let replaced = try #require(await server.paths().min())
        let size = try #require(await server.data(replaced)).count
        let foreign = Data(repeating: 0x42, count: size)
        await server.put(replaced, foreign)

        #expect(await place.clean().isEmpty)  // the others are verified ours and removed, the replacement is not ours
        #expect(await server.paths() == [replaced])
        #expect(await server.data(replaced) == foreign)
    }

    @Test func aRacyWriteOfOursIsRemovedAfterTheContentIsVerified() async throws {
        let server = InMemoryRemoteServer()
        let place = ConversionPlace(UnreliableVersions(base: InMemorySyncAdapter(server: server)))
        _ = try await VaultConversion.transfer(
            local: await vault(TestClock()), destination: PlaintextGuardAdapter(place.adapter), options: options,
            storage: InMemoryStateStorage())
        #expect(await server.paths().count == 4)

        #expect(await place.clean().isEmpty)
        #expect(await server.paths().isEmpty)
    }

    @Test func anObjectWhoseContentCannotBeVerifiedStaysAndIsReported() async throws {
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let place = ConversionPlace(
            UnreliableVersions(base: FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks)))
        _ = try await VaultConversion.transfer(
            local: await vault(TestClock()), destination: PlaintextGuardAdapter(place.adapter), options: options,
            storage: InMemoryStateStorage())
        hooks.setFault { operation, _ in operation == "read" ? .networkBefore : nil }

        let left = await place.clean()
        #expect(left.count == 4)
        #expect(await server.paths().count == 4)
    }
}
