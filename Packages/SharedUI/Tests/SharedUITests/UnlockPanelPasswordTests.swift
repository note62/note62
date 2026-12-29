import Foundation
@_spi(Testing) import LockKit
import Testing

@testable import SharedUI

/// When the unlock screen shows the password and when only the link to it (docs/16).
@MainActor
@Suite struct UnlockPanelPasswordTests {
    private struct LockoutBiometrics: LockBiometricAuthenticator {
        let isLockedOut = Flag()
        var isAvailable: Bool { !isLockedOut.isSet }
        func authenticate(reason: String) async throws {}
    }

    private let unavailable = LockText.message(LockModelError.biometricsUnavailable)
    private let failed = LockText.message(LockModelError.biometricsFailed)

    /// The files have to stay as long as the test.
    private let folder: TempFolder

    init() throws { folder = try lockNotesFolder() }

    /// Locked notes whose key is stored for the biometry.
    private func locked(_ store: MemoryKeyStore, biometrics: Bool = true) async throws -> VaultLockModel {
        let locks = VaultLockModel(vaultRoot: folder.url, services: lockServices(store: store, biometrics: biometrics))
        _ = try await locks.setUp(password: "pw", withRecovery: true)
        locks.lock()
        return locks
    }

    @Test func theLinkOpensThePasswordUntilTheScreenComesUpAgain() async throws {
        let panel = UnlockPanelModel(locks: try await locked(MemoryKeyStore()))
        await panel.comeUp(asksAtOnce: false)
        #expect(panel.canUseBiometrics && !panel.showsPassword && !panel.typesPassword)

        panel.showPassword()
        #expect(panel.showsPassword && panel.typesPassword)
        #expect(panel.canUseBiometrics, "the button of the biometry stays")
        panel.showsRecovery = true
        panel.password = "typed"

        await panel.comeUp(asksAtOnce: false)
        #expect(!panel.showsPassword && !panel.typesPassword && !panel.showsRecovery)
        #expect(panel.password.isEmpty)
    }

    @Test func withoutBiometryThePasswordIsThereAtOnce() async throws {
        let panel = UnlockPanelModel(locks: try await locked(MemoryKeyStore(), biometrics: false))
        #expect(!panel.canUseBiometrics && panel.showsPassword, "before anything is checked")
        await panel.comeUp(asksAtOnce: true)
        #expect(!panel.canUseBiometrics && panel.showsPassword && !panel.typesPassword)
        #expect(panel.error == nil && panel.hint == nil)
    }

    @Test func withoutAKeyOnThisDeviceThePasswordIsThereAtOnce() async throws {
        let store = MemoryKeyStore()
        let locks = try await locked(store)
        await store.invalidate()
        let panel = UnlockPanelModel(locks: locks)
        await panel.comeUp(asksAtOnce: true)
        #expect(!panel.canUseBiometrics && panel.showsPassword)
        #expect(panel.error == nil && panel.hint == unavailable)

        // The password stores the key again.
        panel.password = "pw"
        await panel.unlockWithPassword()
        #expect(locks.state == .unlocked && panel.canUseBiometrics)
        locks.lock()
        await panel.comeUp(asksAtOnce: false)
        #expect(panel.canUseBiometrics && !panel.showsPassword && panel.hint == nil)
    }

    @Test func aKeychainThatFailedLeavesOnlyThePassword() async throws {
        let store = MemoryKeyStore()
        await store.setFailsToStore(true)
        let panel = UnlockPanelModel(locks: try await locked(store))
        await panel.comeUp(asksAtOnce: true)
        #expect(!panel.canUseBiometrics && panel.showsPassword)
    }

    @Test func aCancelledBiometryKeepsTheLink() async throws {
        let store = MemoryKeyStore()
        let locks = try await locked(store)
        await store.setLoadError(LockDeviceKeyCancelled())
        let panel = UnlockPanelModel(locks: locks)
        await panel.comeUp(asksAtOnce: true)
        #expect(locks.state == .locked)
        #expect(panel.hint == nil && panel.error == nil, "the person knows")
        #expect(panel.canUseBiometrics && !panel.showsPassword)
    }

    @Test func aFailedBiometrySaysSoAndKeepsTheLink() async throws {
        let store = MemoryKeyStore()
        let locks = try await locked(store)
        await store.setLoadError(LockError.io("not recognized"))
        let panel = UnlockPanelModel(locks: locks)
        await panel.comeUp(asksAtOnce: true)
        #expect(locks.state == .locked && panel.hint == failed && panel.error == nil)
        #expect(panel.canUseBiometrics && !panel.showsPassword)
    }

    /// Too many attempts: the device offers no biometry until its passcode was entered.
    @Test func aLockedOutBiometryOpensThePasswordAndDoesNotSayThatTheKeyIsMissing() async throws {
        let store = MemoryKeyStore()
        let biometrics = LockoutBiometrics()
        var services = lockServices(store: store)
        services.biometrics = biometrics
        let locks = VaultLockModel(vaultRoot: folder.url, services: services)
        _ = try await locks.setUp(password: "pw", withRecovery: false)
        locks.lock()
        let panel = UnlockPanelModel(locks: locks)
        await panel.comeUp(asksAtOnce: false)
        #expect(!panel.showsPassword)
        await store.setLoadError(LockError.io("locked out"))
        biometrics.isLockedOut.set()
        await panel.unlockWithBiometrics()
        #expect(!panel.canUseBiometrics && panel.showsPassword && panel.hint == failed)
    }

    @Test func aFailureThatEndsTheBiometryOpensThePassword() async throws {
        let store = MemoryKeyStore()
        let panel = UnlockPanelModel(locks: try await locked(store))
        await panel.comeUp(asksAtOnce: false)
        #expect(!panel.showsPassword)
        // The set of fingerprints changed meanwhile.
        await store.invalidate()
        await panel.unlockWithBiometrics()
        #expect(!panel.canUseBiometrics && panel.showsPassword && panel.hint == unavailable)
        #expect(!panel.typesPassword)
    }

    @Test func theRecoveryKeyStartsWithThePasswordPartOpen() async throws {
        let locks = try await locked(MemoryKeyStore())
        let panel = UnlockPanelModel(locks: locks, startsWithRecovery: true)
        #expect(panel.showsPassword && panel.showsRecovery)
        await panel.comeUp(asksAtOnce: true)
        #expect(panel.showsPassword && panel.showsRecovery && locks.state == .locked)
        panel.showsRecovery = false
        #expect(panel.showsPassword)
    }

    @Test func aWrongPasswordKeepsThePartOpen() async throws {
        let panel = UnlockPanelModel(locks: try await locked(MemoryKeyStore()))
        await panel.comeUp(asksAtOnce: false)
        panel.showPassword()
        panel.password = "wrong"
        await panel.unlockWithPassword()
        #expect(panel.showsPassword)
        #expect(panel.error == LockText.message(LockModelError.wrongPassword))
    }

    @Test func theBiometryAsksByItselfOnlyWhenTheScreenWantsIt() async throws {
        let locks = try await locked(MemoryKeyStore())
        let panel = UnlockPanelModel(locks: locks)
        await panel.comeUp(asksAtOnce: false)
        #expect(locks.state == .locked)
        await panel.comeUp(asksAtOnce: true)
        #expect(locks.state == .unlocked)
    }
}
