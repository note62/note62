import Foundation
import LockKit

@testable import SyncKit

/// Argon2id with 64 KiB and bounds that accept it: a test must not wait for 64 MiB.
let fastEncryption = VaultEncryptionConfiguration(
    timeCost: 2, memoryKiB: 64, parallelism: 1,
    policy: VaultEncryptionPolicy(
        minimumTimeCost: 1, maximumTimeCost: 6, minimumMemoryKiB: 8, maximumMemoryKiB: 262_144, maximumParallelism: 4))

/// A password with characters outside ASCII, so that every test also covers the NFC handling.
let testPassword = "correct horse Příliš"

/// The key of the format vectors: bytes 0 to 31.
let fixedVaultKey: VaultKey = {
    do { return try VaultKey(rawBytes: Data(0..<32)) } catch { fatalError("\(error)") }
}()

func hexData(_ hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        data.append(UInt8(hex[index..<next], radix: 16) ?? 0)
        index = next
    }
    return data
}

typealias Opened = VaultEncryption.Unlocked

/// An encrypted vault on `server`, created the way the app does it (a header written to an empty store).
func createVault(on server: InMemoryRemoteServer, password: String = testPassword) async throws -> Opened {
    try await VaultEncryption.create(
        on: InMemorySyncAdapter(server: server), password: password, configuration: fastEncryption)
}

/// A second device that opens the vault with the password.
func openVault(on server: InMemoryRemoteServer, password: String = testPassword) async throws -> Opened {
    try await VaultEncryption.unlock(
        InMemorySyncAdapter(server: server), password: password, configuration: fastEncryption)
}

extension TestDevice {
    init(_ name: String, clock: TestClock, encrypted adapter: EncryptedSyncAdapter) {
        self.init(name, clock: clock, adapter: adapter, hooks: AdapterHooks())
    }
}

/// Everything on the server except the header, as `[encrypted path: bytes]`.
func storedFiles(_ server: InMemoryRemoteServer) async -> [String: Data] {
    await server.snapshot.filter { $0.key != VaultHeader.fileName }
}
