import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The device key store of the tests: an in-memory dictionary instead of the Keychain.
actor MemoryKeyStore: LockDeviceKeyStore {
    private var items: [String: Data] = [:]
    private var failsToStore = false

    func setFailsToStore(_ value: Bool) { failsToStore = value }
    func has(_ kid: String) -> Bool { items[kid] != nil }
    func invalidate() { items.removeAll() }

    func store(rawPrivateKey: Data, kid: String) async throws {
        if failsToStore { throw LockError.io("no keychain") }
        items[kid] = rawPrivateKey
    }
    /// What `load` throws: the person cancelled, or the biometry failed.
    private var loadError: (any Error)?
    func setLoadError(_ error: any Error) { loadError = error }
    func holds(kid: String) async -> Bool { has(kid) }
    func load(kid: String) async throws -> Data? {
        if let loadError { throw loadError }
        return items[kid]
    }
    func remove(kid: String) async throws { items[kid] = nil }
}

/// A key store whose `load` waits until the test lets it go: the unlock is "in progress" for as long as it wants.
actor GatedKeyStore: LockDeviceKeyStore {
    private let inner = MemoryKeyStore()
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false
    private var holds = false

    func holdLoads() { holds = true }

    func release() {
        holds = false
        gate?.resume()
        gate = nil
    }

    func store(rawPrivateKey: Data, kid: String) async throws {
        try await inner.store(rawPrivateKey: rawPrivateKey, kid: kid)
    }
    func remove(kid: String) async throws { try await inner.remove(kid: kid) }

    func load(kid: String) async throws -> Data? {
        if holds {
            isWaiting = true
            await withCheckedContinuation { gate = $0 }
            isWaiting = false
        }
        return try await inner.load(kid: kid)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

struct FakeBiometrics: LockBiometricAuthenticator {
    var isAvailable = true
    func authenticate(reason: String) async throws {}
}

/// A clock the tests move.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

let secret = "kolibrik-tajne-slovo"

func lockServices(
    clock: TestClock = TestClock(), store: (any LockDeviceKeyStore)? = nil, biometrics: Bool = true,
    idle: TimeInterval = 300, hybridSupported: Bool = LockKeySuite.hybrid.isSupportedHere
) -> LockServices {
    LockServices(
        keyStore: store, biometrics: store == nil ? nil : FakeBiometrics(isAvailable: biometrics),
        now: { clock.now }, idleTimeout: idle, policy: .testing,
        kdf: KDFParameters.argon2id(timeCost: 1, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 7, count: 16)),
        hybridSupported: hybridSupported)
}

@MainActor
func makeLockSession(
    _ folder: TempFolder, services: LockServices, indexed: Bool = false, indexFolder: URL? = nil,
    pollInterval: TimeInterval = 0.1, autosave: Duration = .milliseconds(50), preferences: UserDefaults? = nil
) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let indexFolder =
        indexFolder
        ?? folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
    let session = VaultSession(
        vault: vault, watcherBackend: .polling(interval: pollInterval), autosaveDelay: autosave,
        indexLocation: indexed ? .directory(indexFolder) : .none, lockServices: services, preferences: preferences)
    await session.start()
    if indexed { await session.waitForIndex() }
    return session
}

func lockNotesFolder() throws -> TempFolder {
    let folder = try TempFolder()
    try folder.write("Secret.md", "# Secret\n\n\(secret) a heslo k wifi\n")
    try folder.write("Public.md", "# Public\n\nnic zvlastniho\n")
    try folder.write("Private/One.md", "# One\n\n\(secret)\n")
    try folder.write("Private/Deep/Two.md", "# Two\n\n\(secret)\n")
    return folder
}

func fileBytes(_ folder: TempFolder, _ path: String) throws -> Data {
    try Data(contentsOf: folder.url.appendingPathComponent(path))
}

func dataContains(_ data: Data, _ word: String) -> Bool { data.range(of: Data(word.utf8)) != nil }

/// Every file below `url` (hidden ones too) that holds `word`.
func filesContaining(_ word: String, below url: URL) -> [String] {
    guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return [] }
    var found: [String] = []
    for case let file as URL in walker {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), !isDirectory.boolValue,
            let data = try? Data(contentsOf: file)
        else { continue }
        if dataContains(data, word) { found.append(file.path) }
    }
    return found
}
