import Foundation
import LockKit
import Observation

#if canImport(Darwin)
import Darwin
#endif

/// What the app lends to the lock model of a vault (docs/16): the device key store (the Keychain), the biometric
/// gate, the clock and the timings. Tests replace all of them.
public struct LockServices: Sendable {
    /// Device-local cache of the unlocked private key (Keychain with `SecAccessControl`). `nil`: the password is
    /// the only way to unlock.
    public var keyStore: (any LockDeviceKeyStore)?
    public var biometrics: (any LockBiometricAuthenticator)?
    /// The clock of the automatic locking.
    public var now: @Sendable () -> Date
    /// Seconds without activity until the notes lock again (docs/16: 5 minutes). `0` turns it off.
    public var idleTimeout: TimeInterval
    public var policy: LockPolicy
    /// Parameters of the password KDF for new key pairs (`nil`: the standard ones).
    public var kdf: KDFParameters?
    /// Whether this device can use the hybrid post-quantum suite (docs/16). New key pairs are hybrid when it can and
    /// classical otherwise; the model says which. Tests set it to simulate an older system.
    public var hybridSupported: Bool

    public init(
        keyStore: (any LockDeviceKeyStore)? = nil, biometrics: (any LockBiometricAuthenticator)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }, idleTimeout: TimeInterval = 300,
        policy: LockPolicy = .standard, kdf: KDFParameters? = nil,
        hybridSupported: Bool = LockKeySuite.hybrid.isSupportedHere
    ) {
        self.keyStore = keyStore
        self.biometrics = biometrics
        self.now = now
        self.idleTimeout = idleTimeout
        self.policy = policy
        self.kdf = kdf
        self.hybridSupported = hybridSupported
    }
}

public enum VaultLockState: Equatable, Sendable {
    /// The vault has no lock keys yet.
    case notConfigured
    /// Keys exist, the private key is not in memory.
    case locked
    /// The private key is in memory: locked notes can be opened and edited.
    case unlocked
}

/// Why a lock action failed. Never carries a password or key material.
public enum LockModelError: Error, Equatable, Sendable {
    case notConfigured
    /// Someone (another device, `n62`, another window) set the keys up first: use the password of that pair.
    case alreadyConfigured
    /// Key files exist but `.note62/locked.json` does not: nothing is created over them.
    case orphanKeys
    case emptyPassword
    case wrongPassword
    case wrongRecoveryKey
    case invalidRecoveryKey
    case noRecoveryKey
    case notUnlocked
    /// The notes were locked (the screen locked, the Mac went to sleep) while the key was being derived: nothing was
    /// unlocked.
    case interrupted
    /// Nothing is stored for the biometry on this device (or its set changed): the password is needed once.
    case biometricsUnavailable
    /// The person was not recognized, or the biometry is locked out.
    case biometricsFailed
    case biometricsCancelled
    /// The vault (or a file) uses the hybrid post-quantum protection and this device or system cannot do it.
    case hybridUnsupported
    /// The action would move a hybrid key to a classical one, which is never done.
    case downgradeRefused
    case failed(String)

    static func from(_ error: any Error) -> LockModelError {
        if let known = error as? LockModelError { return known }
        guard let lock = error as? LockError else { return .failed("unexpected error") }
        switch lock {
        case .wrongPassword: return .wrongPassword
        case .wrongRecoveryKey: return .wrongRecoveryKey
        case .invalidRecoveryKey: return .invalidRecoveryKey
        case .noRecoveryKey: return .noRecoveryKey
        case .emptyPassword: return .emptyPassword
        case .hybridUnsupported: return .hybridUnsupported
        case .downgradeRefused: return .downgradeRefused
        default: return .failed(String(describing: lock))
        }
    }
}

/// The lock keys of one vault window: set-up, unlocking (password, Touch ID, recovery key), the unlocked
/// session in memory and the automatic locking after inactivity (docs/16).
///
/// The private key lives only in memory (and, wrapped by biometrics, in the Keychain through
/// ``LockServices/keyStore``). Locking drops it. The password is never stored or logged.
@MainActor
@Observable
public final class VaultLockModel {
    public private(set) var state: VaultLockState = .notConfigured
    /// The primary key pair has a recovery key.
    public private(set) var hasRecoveryKey = false
    /// The suite of the primary key pair (`nil`: no keys yet). `.classical` means the notes are not protected against a
    /// future quantum computer; the settings say so.
    public private(set) var suite: LockKeySuite?
    /// Whether this device can use the hybrid suite (a new pair is hybrid only then).
    public var hybridSupported: Bool { services.hybridSupported }
    /// Set when the key files cannot be read (damaged, newer format); the notes stay locked.
    public private(set) var problem: String?
    /// The last locking was postponed because the open note could not be saved.
    public private(set) var lockBlocked = false
    /// Grows when a protected journal opened or closed (ADR 0015); what shows protected content follows it.
    public internal(set) var journalRevision = 0
    /// Counts the requests to lock. An unlock that started before one of them must not unlock afterwards.
    private var lockRequests = 0
    /// The unlocked key could not be stored in the Keychain (for example an unsigned build): Touch ID is not
    /// offered, the password still works.
    public private(set) var deviceKeyStoreFailed = false
    /// Whether the key for the biometry is stored on this device; `nil` until ``checkDeviceKey()`` or an unlock knows.
    public private(set) var hasDeviceKey: Bool?
    /// Seconds of inactivity until the notes lock (`0`: never).
    public var idleTimeout: TimeInterval
    /// Whether an unlock with the password also stores the key for Touch ID.
    public var remembersOnDevice = true

    @ObservationIgnored let services: LockServices
    @ObservationIgnored let storage: LockKeyStorage
    /// This device in the transition journal (docs/16); only tests change it.
    @ObservationIgnored var journalDeviceID = VaultSession.persistentLockDeviceID()
    /// The crash recovery while it runs: a new transition waits for it.
    @ObservationIgnored var recovery: Task<Void, Never>?
    @ObservationIgnored private(set) var session: LockSession? {
        didSet { sessionHolder.set(session) }
    }
    /// The session for code that runs off the main thread and may outlive the lock (the reader of an editor that was
    /// closed with unsaved text): it holds nothing once the vault is locked, so no private key stays reachable.
    @ObservationIgnored let sessionHolder = LockSessionHolder()
    @ObservationIgnored private var lastActivity: Date
    /// Called before the key leaves the memory: the vault session saves and closes the open locked note. `false`
    /// postpones the locking.
    @ObservationIgnored var willLock: (@MainActor () -> Bool)?
    @ObservationIgnored var didUnlock: (@MainActor () -> Void)?
    /// Called when the key has left the memory: the journals close.
    @ObservationIgnored var didLock: (@MainActor () -> Void)?
    /// Called with every tick.
    @ObservationIgnored var didTick: (@MainActor () -> Void)?
    @ObservationIgnored private var lockObservers: [(id: UUID, handler: @MainActor () -> Void)] = []
    @ObservationIgnored private var unlockObservers: [@MainActor () -> Void] = []

    /// Calls `handler` whenever the key got into the memory (the preview shows the protected attachments again).
    public func onUnlocked(_ handler: @escaping @MainActor () -> Void) { unlockObservers.append(handler) }

    /// Calls `handler` whenever the key leaves the memory (the vault was locked, by hand or automatically). The
    /// preview uses it to drop the protected attachments it has rendered. Returns the function that removes the
    /// observer.
    @discardableResult
    public func onLocked(_ handler: @escaping @MainActor () -> Void) -> @MainActor @Sendable () -> Void {
        let id = UUID()
        lockObservers.append((id, handler))
        return { [weak self] in self?.lockObservers.removeAll { $0.id == id } }
    }

    /// Tells the observers that protected content must go; also when only a journal closed.
    func notifyLocked() { for observer in lockObservers { observer.handler() } }

    /// Tells the observers that protected content can be read again; also when only a journal opened.
    func notifyUnlocked() { for handler in unlockObservers { handler() } }

    public init(vaultRoot: URL, services: LockServices = LockServices()) {
        self.services = services
        self.storage = LockKeyStorage(vaultRoot: vaultRoot)
        self.idleTimeout = services.idleTimeout
        self.lastActivity = services.now()
        refresh()
    }

    public var biometricsAvailable: Bool { services.keyStore != nil && services.biometrics?.isAvailable == true }

    /// Whether the biometry can unlock now, as far as it is known without asking for it.
    public var canUnlockWithBiometrics: Bool {
        biometricsAvailable && !deviceKeyStoreFailed && hasDeviceKey != false
    }

    /// Finds out whether the key for the biometry is stored; nobody is asked for anything.
    func checkDeviceKey() async {
        guard biometricsAvailable, let store = services.keyStore, let kid = try? storage.loadIndex()?.primaryKid
        else { return }
        hasDeviceKey = await store.holds(kid: kid)
    }

    // MARK: - State

    /// Reads the key files again (another device, `n62` or another window may have changed them).
    public func refresh() {
        let wasUnlocked = state == .unlocked
        defer {
            if wasUnlocked && state != .unlocked {
                notifyLocked()
                didLock?()
            }
        }
        do {
            guard let index = try storage.loadIndex() else {
                state = .notConfigured
                session = nil
                hasRecoveryKey = false
                suite = nil
                problem = nil
                return
            }
            let files = try storage.loadKeyFiles()
            guard let primary = files.first(where: { $0.kid == index.primaryKid }) else {
                throw LockError.invalidKeyFile("the primary key file is missing")
            }
            hasRecoveryKey = primary.hasRecoveryKey
            suite = primary.suite
            problem = nil
            if let session, session.primary.kid == primary.kid {
                state = .unlocked
            } else {
                session = nil
                state = .locked
            }
        } catch {
            session = nil
            state = .locked
            problem = String(describing: error)
        }
    }

    /// The public key that new locked files are encrypted to. Needs no password.
    public func publicKey() throws -> LockPublicKey {
        try primaryFile().file.lockPublicKey
    }

    private func primaryFile() throws -> (file: LockKeyFile, all: [LockKeyFile]) {
        guard let index = try storage.loadIndex() else { throw LockModelError.notConfigured }
        let files = try storage.loadKeyFiles()
        guard let primary = files.first(where: { $0.kid == index.primaryKid }) else {
            throw LockModelError.failed("the primary key file is missing")
        }
        return (primary, files)
    }

    // MARK: - Set-up

    /// Creates the key pair of the vault and unlocks it. Returns the recovery key, to show once. The creation is
    /// serialized with `n62 lock` and other windows by the lock file `.note62/locked.json.lock`: when the keys
    /// appeared in the meantime, nothing is created and ``LockModelError/alreadyConfigured`` is thrown.
    public func setUp(password: String, withRecovery: Bool) async throws -> RecoveryKey? {
        guard !password.isEmpty else { throw LockModelError.emptyPassword }
        let storage = storage
        let kdf = services.kdf
        let policy = services.policy
        // Hybrid where the device can, classical otherwise; never silent: `suite` and the settings show which.
        let suite: LockKeySuite = services.hybridSupported ? .hybrid : .classical
        let created: LockKeyFile.Created
        let requests = lockRequests
        do {
            created = try await OffMain.job {
                let pair = try LockKeyFile.create(
                    password: password, suite: suite, withRecovery: withRecovery, kdf: kdf, policy: policy)
                try KeySetupLock.withLock(vaultRoot: storage.vaultRoot) {
                    // Read again after the lock was taken: two first set-ups must end with one pair.
                    if try storage.loadIndex() != nil { throw LockModelError.alreadyConfigured }
                    guard try storage.loadKeyFiles().isEmpty else { throw LockModelError.orphanKeys }
                    // The key file first: after a crash in between the vault has a pair nothing refers to.
                    try storage.save(pair.file)
                    try storage.save(try LockedIndex(primaryKid: pair.file.kid))
                }
                return pair
            }.value
        } catch {
            refresh()
            throw LockModelError.from(error)
        }
        try ensureNotLocked(since: requests)
        activate(created.unlocked, files: [created.file])
        await rememberOnDevice(created.unlocked)
        return created.recoveryKey
    }

    // MARK: - Unlocking

    public func unlock(password: String) async throws {
        guard !password.isEmpty else { throw LockModelError.emptyPassword }
        let (file, files) = try loadForUnlock()
        let policy = services.policy
        let requests = lockRequests
        let key = try await openKey { try file.unlock(password: password, policy: policy) }
        try ensureNotLocked(since: requests)
        activate(key, files: files)
        await rememberOnDevice(key)
    }

    /// Touch ID: the key comes from the device key store, whose access control asks for the biometry.
    public func unlockWithBiometrics() async throws {
        guard let store = services.keyStore else { throw LockModelError.biometricsUnavailable }
        guard biometricsAvailable else { throw await biometricsFailure(store) }
        let (file, files) = try loadForUnlock()
        // Before the cached key is touched: a pair this system cannot use is not a stale item to forget.
        guard file.suite.isSupportedHere else { throw LockModelError.hybridUnsupported }
        let requests = lockRequests
        let raw: Data?
        do {
            raw = try await store.load(kid: file.kid)
        } catch is LockDeviceKeyCancelled {
            throw LockModelError.biometricsCancelled
        } catch {
            throw await biometricsFailure(store)
        }
        guard let raw else {  // never stored or invalidated
            hasDeviceKey = false
            throw LockModelError.biometricsUnavailable
        }
        try ensureNotLocked(since: requests)
        do {
            let key = try UnlockedKey(kid: file.kid, rawPrivateKey: raw, matching: file)
            activate(key, files: files)
        } catch {
            // A stale item (another key pair): forget it, the password is needed.
            try? await store.remove(kid: file.kid)
            hasDeviceKey = false
            throw LockModelError.biometricsUnavailable
        }
    }

    /// Why the biometry did not unlock: there is no key for it, or it failed.
    private func biometricsFailure(_ store: any LockDeviceKeyStore) async -> LockModelError {
        guard let kid = try? storage.loadIndex()?.primaryKid else { return .biometricsUnavailable }
        let isStored = await store.holds(kid: kid)
        hasDeviceKey = isStored
        return isStored ? .biometricsFailed : .biometricsUnavailable
    }

    /// Unlocks with the 24 words of the recovery key.
    public func unlock(recoveryPhrase: String) async throws {
        let (file, files) = try loadForUnlock()
        let recovery = try parse(recoveryPhrase)
        let requests = lockRequests
        let key = try await openKey { try file.unlock(recoveryKey: recovery) }
        try ensureNotLocked(since: requests)
        activate(key, files: files)
        await rememberOnDevice(key)
    }

    /// Forgotten password: sets a new one with the recovery key and unlocks.
    public func resetPassword(recoveryPhrase: String, newPassword: String) async throws {
        guard !newPassword.isEmpty else { throw LockModelError.emptyPassword }
        let (file, files) = try loadForUnlock()
        let recovery = try parse(recoveryPhrase)
        let storage = storage
        let kdf = services.kdf
        let policy = services.policy
        let result: (key: UnlockedKey, file: LockKeyFile)
        let requests = lockRequests
        do {
            result = try await OffMain.job {
                let key = try file.unlock(recoveryKey: recovery)
                let changed = try file.resettingPassword(
                    recoveryKey: recovery, to: newPassword, kdf: kdf, policy: policy)
                try storage.save(changed)
                return (key, changed)
            }.value
        } catch { throw LockModelError.from(error) }
        // The new password is saved; the notes stay locked when they were locked meanwhile.
        try ensureNotLocked(since: requests)
        activate(result.key, files: files.map { $0.kid == result.file.kid ? result.file : $0 })
        await rememberOnDevice(result.key)
    }

    /// Creates (or replaces) the recovery key of an unlocked vault and returns it, to show once.
    public func addRecoveryKey() throws -> RecoveryKey {
        guard let session else { throw LockModelError.notUnlocked }
        do {
            let (file, _) = try primaryFile()
            let changed = try file.settingRecoveryKey(using: session.primary)
            try storage.save(changed.file)
            hasRecoveryKey = true
            return changed.recoveryKey
        } catch { throw LockModelError.from(error) }
    }

    /// Removes the key stored for Touch ID (the notes keep working with the password).
    public func forgetDeviceKey() async {
        guard let store = services.keyStore, let kid = try? primaryFile().file.kid else { return }
        try? await store.remove(kid: kid)
    }

    private func parse(_ phrase: String) throws -> RecoveryKey {
        do { return try RecoveryKey(phrase: phrase) } catch { throw LockModelError.invalidRecoveryKey }
    }

    private func loadForUnlock() throws -> (LockKeyFile, [LockKeyFile]) {
        do {
            let (file, all) = try primaryFile()
            return (file, all)
        } catch { throw LockModelError.from(error) }
    }

    /// Runs the (slow) key derivation off the main thread.
    private func openKey(_ work: @escaping @Sendable () throws -> UnlockedKey) async throws -> UnlockedKey {
        do { return try await OffMain.job(work).value } catch {
            throw LockModelError.from(error)
        }
    }

    /// Throws when the notes were asked to lock after `requests` was read: the unlock is dropped, so the key that
    /// was derived in the meantime never gets into the session.
    private func ensureNotLocked(since requests: Int) throws {
        guard requests == lockRequests else { throw LockModelError.interrupted }
    }

    private func activate(_ key: UnlockedKey, files: [LockKeyFile]) {
        session = LockSession(primary: key, keyFiles: files)
        state = .unlocked
        hasRecoveryKey = files.first { $0.kid == key.kid }?.hasRecoveryKey ?? false
        suite = key.suite
        problem = nil
        lockBlocked = false
        lastActivity = services.now()
        didUnlock?()
        notifyUnlocked()
    }

    private func rememberOnDevice(_ key: UnlockedKey) async {
        guard remembersOnDevice, biometricsAvailable, let store = services.keyStore else { return }
        do {
            try await store.store(rawPrivateKey: key.rawPrivateKey, kid: key.kid)
            deviceKeyStoreFailed = false
            hasDeviceKey = true
        } catch {
            deviceKeyStoreFailed = true
        }
    }

    // MARK: - Locking

    /// Drops the key from memory (after the open locked note was saved and closed). Returns `false` when that was
    /// not possible and the notes stay unlocked.
    @discardableResult
    public func lock() -> Bool {
        lockRequests += 1
        // The open locked note is closed also when the state was set to locked by something else (the key files were
        // read again): its text must not stay on the screen.
        if let willLock, !willLock() {
            lockBlocked = true
            return false
        }
        guard state == .unlocked else { return true }
        session = nil
        state = .locked
        lockBlocked = false
        notifyLocked()
        didLock?()
        return true
    }

    /// The user saw the notice that the locking was postponed.
    public func dismissLockBlocked() { lockBlocked = false }

    /// The user did something in the window (a key, a click): postpones the automatic locking.
    public func noteActivity() {
        lastActivity = services.now()
    }

    /// Locks when nothing happened for ``idleTimeout`` seconds. The app calls it every few seconds.
    @discardableResult
    public func tick() -> Bool {
        defer { didTick?() }
        guard state == .unlocked, idleTimeout > 0 else { return false }
        guard services.now().timeIntervalSince(lastActivity) >= idleTimeout else { return false }
        return lock()
    }

    /// The unlocked keys for decrypting (a value, usable off the main thread).
    var currentSession: LockSession? { session }
}

/// The exclusive advisory lock (`flock(2)`) on `.note62/locked.json.lock` that serializes the first creation of the
/// lock keys of a vault. `n62 lock` takes the same lock, so the app and the CLI never create two pairs.
enum KeySetupLock {
    static func withLock<T>(vaultRoot: URL, _ body: () throws -> T) throws -> T {
        let folder = vaultRoot.appendingPathComponent(".note62", isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw LockModelError.failed("cannot create the .note62 folder")
        }
        let path = folder.appendingPathComponent("locked.json.lock").path
        let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw LockModelError.failed("cannot open the lock file") }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw LockModelError.failed("cannot lock the lock file") }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}

/// The session of the unlocked vault as it is now, readable from any thread; empty while the vault is locked.
final class LockSessionHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var session: LockSession?

    var current: LockSession? { lock.withLock { session } }

    func set(_ value: LockSession?) { lock.withLock { session = value } }
}
