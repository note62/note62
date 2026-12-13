import Foundation
import Testing

@testable import SyncKit

/// The fuzz test of the engine (``FuzzTests``) with every device connected through the encryption layer. Same
/// invariants: convergence and no loss. The server holds only encrypted files, "another client" (a script, a second
/// app) reads and writes through the layer too, so its changes are real changes of vault files.
@Suite struct EncryptedFuzzTests {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }
    private static var seedCount: Int { Int(environment["SYNCKIT_FUZZ_SEEDS"] ?? "") ?? 25 }
    private static var firstSeed: UInt64 { UInt64(environment["SYNCKIT_FUZZ_SEED"] ?? "") ?? 1 }
    private static var stepCount: Int { Int(environment["SYNCKIT_FUZZ_STEPS"] ?? "") ?? 70 }

    @Test func fuzzConvergenceAndNoLossThroughEncryption() async throws {
        var failures = 0
        for offset in 0..<Self.seedCount {
            let seed = Self.firstSeed + UInt64(offset)
            let backend = try await EncryptedFuzzBackend.make()
            let scenario = FuzzScenario(seed: seed, steps: Self.stepCount, backend: backend)
            var violations = await scenario.run()
            violations += await backend.serverLeaks()
            if !violations.isEmpty {
                failures += 1
                let trace = scenario.ledger.trace.suffix(80).joined(separator: "\n")
                let header =
                    "encrypted fuzz seed \(seed) failed (repeat: SYNCKIT_FUZZ_SEED=\(seed) SYNCKIT_FUZZ_SEEDS=1):"
                Issue.record(
                    Comment(rawValue: "\(header)\n\(violations.joined(separator: "\n"))\n--- trace ---\n\(trace)"))
                if failures >= 3 { break }
            }
        }
    }
}

/// The in-memory server with an encrypted vault on it. Devices connect through ``EncryptedSyncAdapter``; the test
/// client and the inspection read and write through another handle of the same vault.
final class EncryptedFuzzBackend: FuzzBackend, @unchecked Sendable {
    private let base: InMemoryBackend
    private let key: VaultKey
    private let admin: EncryptedSyncAdapter

    private init(base: InMemoryBackend, key: VaultKey, admin: EncryptedSyncAdapter) {
        self.base = base
        self.key = key
        self.admin = admin
    }

    static func make() async throws -> EncryptedFuzzBackend {
        let backend = InMemoryBackend()
        let created = try await VaultEncryption.create(
            on: InMemorySyncAdapter(server: backend.server), password: testPassword, withRecoveryKey: false,
            configuration: fastEncryption)
        return EncryptedFuzzBackend(base: backend, key: created.key, admin: created.adapter)
    }

    var allowsInterleaving: Bool { base.allowsInterleaving }

    func connect(device index: Int, roller: Roller, hooks: AdapterHooks) async throws -> any SyncAdapter {
        // The faults and interleaving belong to the plain paths above the layer, so the layer below gets its own hooks.
        let raw = try await base.connect(device: index, roller: roller, hooks: AdapterHooks())
        return try await VaultEncryption.unlock(raw, key: key, configuration: fastEncryption)
    }

    func put(_ path: String, _ data: Data) async throws {
        let current = try await admin.stat(path)
        _ = try await admin.write(
            path, data: data, condition: current.map { .matches(version: $0.version) } ?? .createOnly)
    }

    func remove(_ path: String) async throws { try await admin.delete(path, ifVersion: nil) }

    func data(_ path: String) async throws -> Data? {
        do { return try await admin.read(path).data } catch SyncAdapterError.notFound { return nil }
    }

    func snapshot() async throws -> [String: Data] {
        var result: [String: Data] = [:]
        for entry in try await admin.list(since: nil).entries {
            result[entry.path] = try await admin.read(entry.path).data
        }
        return result
    }

    func tearDown() async {}

    /// Nothing on the server is readable: every name is a token without a dot, no content carries a token of the
    /// text the users wrote.
    func serverLeaks() async -> [String] {
        var problems: [String] = []
        for (path, data) in await base.server.snapshot where path != VaultHeader.fileName {
            if path.contains(".") { problems.append("readable name \(path)") }
            if !Ledger.tokens(in: data).isEmpty { problems.append("readable content at \(path)") }
        }
        return problems
    }
}
