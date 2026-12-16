import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

private final class ConversionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.withLock {
            value += 1; return value
        }
    }
}

/// An account store whose saves can be made to fail (the disk refuses the new account).
private final class FailingAccounts: SyncAccountStore, @unchecked Sendable {
    let base: InMemorySyncStores
    private let lock = NSLock()
    private var failing = false

    init(_ base: InMemorySyncStores) { self.base = base }

    func fail(_ value: Bool) { lock.withLock { failing = value } }
    func load(vault: UUID) -> SyncAccount? { base.load(vault: vault) }
    func save(_ account: SyncAccount, vault: UUID) throws {
        if lock.withLock({ failing }) { throw SyncSetupError.keychain("disk refused") }
        try base.save(account, vault: vault)
    }
}

/// Turning encryption on and off by converting the vault to a new empty place (issue #631): through the service, two
/// servers in memory, the old one of which must never change.
@MainActor
@Suite struct SyncConversionTests {
    private let plan = "# Plan\nthe codeword is pelican\n"
    private let newAddress = "https://example.test/new/"

    private func newTarget(_ address: String? = nil, secret: SyncSecret? = nil) -> ConversionTarget {
        ConversionTarget(account: SyncAccount(kind: .webDAV, webDAVURL: address ?? newAddress), secret: secret)
    }

    /// A Mac whose vault is synchronized readable with the server `server`.
    private func plainMac(
        _ server: InMemoryRemoteServer, newPlace: InMemoryRemoteServer
    ) async throws -> EncryptionClient {
        let mac = try EncryptionClient(
            server: server, files: ["Projects/Secret plan.md": plan, "Ideas.md": "# Ideas\nmarmalade\n"])
        mac.backend.place(newPlace, at: newAddress)
        mac.service.start()
        await mac.begin()
        await mac.model.setEnabled(true)
        await mac.service.syncNow()
        #expect(mac.service.conversionBlocker == nil)
        return mac
    }

    /// A Mac whose vault is synchronized encrypted with the server `server`.
    private func encryptedMac(
        _ server: InMemoryRemoteServer, newPlace: InMemoryRemoteServer
    ) async throws -> EncryptionClient {
        let mac = try EncryptionClient(
            server: server, files: ["Projects/Secret plan.md": plan, "Ideas.md": "# Ideas\nmarmalade\n"])
        mac.backend.place(newPlace, at: newAddress)
        mac.service.start()
        _ = try await mac.setUpEncryption()
        await mac.service.syncNow()
        #expect(mac.service.conversionBlocker == nil)
        return mac
    }

    // MARK: Readable to encrypted

    @Test func aReadableVaultIsConvertedToANewEncryptedVaultAndTheOldPlaceStaysAsItWas() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)
        let oldBefore = await old.snapshot

        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        let recovery = try #require(prepared.recoveryKey)
        // Nothing was written yet: the recovery key is shown first.
        #expect(await new.paths().isEmpty)
        let result = try await mac.service.runConversion(prepared)

        #expect(result.direction == .encrypt && result.fileCount >= 2)
        #expect(result.previousPlace.webDAVURL == "https://example.test/dav/")
        #expect(mac.service.account.isEncrypted && mac.service.account.isEnabled)
        #expect(mac.service.account.webDAVURL == newAddress)
        #expect(!mac.service.account.recoveryKeyPending)
        #expect(await mac.keyIsStored())
        #expect(await old.snapshot == oldBefore)
        for (path, data) in await new.snapshot {
            for word in ["Secret", "plan", "Ideas", ".md"] { #expect(!path.contains(word)) }
            for word in ["pelican", "marmalade"] { #expect(!contains(data, word)) }
        }
        #expect(await new.paths().contains("n62-vault.json"))

        // The synchronization goes on with the new place, from the state of the conversion: no download of everything.
        await mac.service.syncNow()
        #expect(mac.service.failure == nil)
        #expect(mac.service.lastReport?.downloaded.isEmpty ?? true)
        try mac.folder.write("Later.md", "# Later\n")
        await mac.service.syncNow()
        await mac.service.syncNow()
        #expect(mac.service.lastReport?.uploaded == ["Later.md"])
        #expect(await old.snapshot == oldBefore)

        // The password and the recovery key open the new vault on another Mac.
        let other = try EncryptionClient(server: new)
        other.service.start()
        await other.join()
        await other.service.syncNow()
        #expect(other.text("Projects/Secret plan.md") == plan)
        #expect(other.text("Later.md") == "# Later\n")
        let adapter = InMemorySyncAdapter(server: new)
        _ = try await VaultEncryption.unlock(adapter, recoveryKey: recovery, configuration: fastEncryption)
    }

    @Test func aWeakPasswordAndAMissingAcknowledgementStopBeforeAnything() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)

        await #expect(throws: SyncSetupError.encryption(.weakPassword)) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: newTarget(), password: "short", acknowledged: true)
        }
        await #expect(throws: SyncSetupError.encryption(.lossNotAcknowledged)) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: newTarget(), password: testVaultPassword, acknowledged: false)
        }
        await #expect(throws: SyncConversionProblem.wrongDirection) {
            _ = try await mac.service.prepareConversion(
                .decrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        }
        #expect(await new.paths().isEmpty)
    }

    // MARK: Encrypted to readable

    @Test func anEncryptedVaultIsConvertedToANewReadablePlaceAndTheKeysGo() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await encryptedMac(old, newPlace: new)
        let oldBefore = await old.snapshot
        #expect(await mac.keyIsStored())

        let prepared = try await mac.service.prepareConversion(
            .decrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        let result = try await mac.service.runConversion(prepared)

        #expect(result.direction == .decrypt && !result.keyRemovalFailed)
        #expect(!mac.service.account.isEncrypted && mac.service.account.isEnabled)
        #expect(mac.service.account.webDAVURL == newAddress)
        #expect(await mac.keyIsStored() == false)
        #expect(await new.text("Projects/Secret plan.md") == plan)
        #expect(await new.data("n62-vault.json") == nil)
        #expect(await old.snapshot == oldBefore)

        await mac.service.syncNow()
        #expect(mac.service.failure == nil)
        try mac.folder.write("Later.md", "# Later\n")
        await mac.service.syncNow()
        await mac.service.syncNow()
        #expect(mac.service.lastReport?.uploaded == ["Later.md"])
        #expect(await new.text("Later.md") == "# Later\n")
        #expect(await old.snapshot == oldBefore)
    }

    @Test func aWrongPasswordOrNoConfirmationLeavesEverythingAsItWas() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await encryptedMac(old, newPlace: new)
        let before = await old.snapshot

        await #expect(throws: SyncSetupError.encryption(.wrongPassword)) {
            _ = try await mac.service.prepareConversion(
                .decrypt, to: newTarget(), password: otherVaultPassword, acknowledged: true)
        }
        await #expect(throws: SyncConversionProblem.disclosureNotAcknowledged) {
            _ = try await mac.service.prepareConversion(
                .decrypt, to: newTarget(), password: testVaultPassword, acknowledged: false)
        }
        #expect(await new.paths().isEmpty)
        #expect(await old.snapshot == before)
        #expect(mac.service.account.isEncrypted && mac.service.account.webDAVURL == "https://example.test/dav/")
        #expect(await mac.keyIsStored())
    }

    @Test func theCopyOfTheKeyInICloudKeychainGoesWithTheKeyOfTheDevice() async throws {
        let cloud = FakeICloudKeychain()
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try EncryptionClient(server: old, files: ["A.md": plan], keys: SharingKeyStore(iCloud: cloud))
        mac.backend.place(new, at: newAddress)
        mac.service.start()
        _ = try await mac.setUpEncryption()
        await mac.service.syncNow()
        try await mac.service.setKeyShared(true)
        #expect(await cloud.vaultIDs.count == 1)

        let prepared = try await mac.service.prepareConversion(
            .decrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        let result = try await mac.service.runConversion(prepared)

        #expect(!result.keyRemovalFailed)
        #expect(await cloud.vaultIDs.isEmpty)
        #expect(await mac.keyIsStored() == false)
    }

    // MARK: What stops a conversion before it starts

    @Test func aPlaceThatIsNotEmptyOrIsTheOldOneIsRefused() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)
        await new.put("foreign.md", "not yours\n")
        let before = await new.snapshot

        await #expect(throws: SyncConversionProblem.targetNotEmpty) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        }
        #expect(await new.snapshot == before)
        for address in [
            "https://example.test/dav/", "https://EXAMPLE.test/dav", "https://example.test/dav/inside/",
            "https://example.test/",
        ] {
            await #expect(throws: SyncConversionProblem.samePlace) {
                _ = try await mac.service.prepareConversion(
                    .encrypt, to: newTarget(address), password: testVaultPassword, acknowledged: true)
            }
        }
    }

    @Test func anEncryptedVaultAtTheNewPlaceIsNotJoinedByAConversion() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)
        _ = try await VaultEncryption.create(
            on: InMemorySyncAdapter(server: new), password: testVaultPassword, configuration: fastEncryption)
        let before = await new.snapshot

        await #expect(throws: SyncConversionProblem.targetNotEmpty) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        }
        #expect(await new.snapshot == before)

        // The same for the other direction: a vault there is not joined, and nothing is written.
        let secondOld = InMemoryRemoteServer()
        let encrypted = try await encryptedMac(secondOld, newPlace: new)
        await #expect(throws: SyncConversionProblem.targetNotEmpty) {
            _ = try await encrypted.service.prepareConversion(
                .decrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        }
        #expect(await new.snapshot == before)
    }

    @Test func aSynchronizationThatIsNotUpToDateDoesNotConvert() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)
        await mac.model.setEnabled(false)
        #expect(mac.service.conversionBlocker == .syncOff)
        await #expect(throws: SyncConversionProblem.notReady(.syncOff)) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        }

        // The server fails: the run that comes first ends with a failure, the vault may not be complete.
        await mac.model.setEnabled(true)
        mac.backend.adapterHooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        await #expect(throws: SyncConversionProblem.notReady(.failure)) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        }
        #expect(await new.paths().isEmpty)
    }

    // MARK: Failure, cancellation: the account stays, the new place is clean

    @Test func aFailureInTheMiddleOfTheUploadLeavesTheOldAccountAndCleansTheNewPlace() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)
        let oldBefore = await old.snapshot
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: newTarget(), password: testVaultPassword, acknowledged: true)
        let writes = ConversionCounter()
        mac.backend.adapterHooks.setFault { operation, _ in
            operation == "write" && writes.next() == 3 ? .networkBefore : nil
        }

        do {
            _ = try await mac.service.runConversion(prepared)
            Issue.record("the conversion should fail")
        } catch let error as SyncConversionError {
            #expect(error.leftovers == 0)
            guard case .connection = error.problem else {
                Issue.record("unexpected \(error.problem)")
                return
            }
        }
        mac.backend.adapterHooks.setFault(nil)
        #expect(await new.paths().isEmpty)
        #expect(await old.snapshot == oldBefore)
        #expect(!mac.service.account.isEncrypted && mac.service.account.webDAVURL == "https://example.test/dav/")
        #expect(await mac.keyIsStored() == false)
        #expect(mac.service.conversion == nil)

        // The synchronization goes on with the old place.
        try mac.folder.write("Later.md", "# Later\n")
        await mac.service.syncNow()
        await mac.service.syncNow()
        #expect(mac.service.lastReport?.uploaded == ["Later.md"])
        #expect(await old.text("Later.md") == "# Later\n")
    }

    @Test func cancellingStopsTheConversionAndCleansTheNewPlace() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)
        let oldBefore = await old.snapshot
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: newTarget(), password: testVaultPassword,
            acknowledged: true)
        let service = mac.service
        let writes = ConversionCounter()
        mac.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "write", writes.next() == 3 { await MainActor.run { service.cancelConversion() } }
        }

        do {
            _ = try await service.runConversion(prepared)
            Issue.record("the conversion should be cancelled")
        } catch let error as SyncConversionError {
            #expect(error.problem == .cancelled && error.leftovers == 0)
        }
        mac.backend.adapterHooks.setInterleave(nil)
        #expect(await new.paths().isEmpty)
        #expect(await old.snapshot == oldBefore)
        #expect(!service.account.isEncrypted && service.account.webDAVURL == "https://example.test/dav/")
        #expect(await mac.keyIsStored() == false)
    }

    @Test func aFailedSwitchPutsEverythingBackAndCleansTheNewPlace() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try EncryptionClient(server: old, files: ["A.md": plan])
        mac.backend.place(new, at: newAddress)
        let accounts = FailingAccounts(mac.stores)
        let service = SyncService(
            vault: mac.vault,
            services: SyncServices(
                accounts: accounts, credentials: mac.stores, backend: mac.backend, keys: mac.keys,
                encryption: fastEncryption, schedule: fastSchedule))
        service.start()
        let model = SyncSettingsModel(service: service)
        await model.load()
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "correct-horse-battery"
        await model.setEnabled(true)
        await service.syncNow()
        let secretBefore = try await mac.stores.secret(for: mac.vault.id)
        let newSecret = SyncSecret.webDAV(user: "other", password: "another-horse-battery")
        let prepared = try await service.prepareConversion(
            .encrypt, to: newTarget(secret: newSecret), password: testVaultPassword, acknowledged: true)
        accounts.fail(true)

        do {
            _ = try await service.runConversion(prepared)
            Issue.record("the switch should fail")
        } catch is SyncConversionError {
        }
        accounts.fail(false)
        #expect(await new.paths().isEmpty)
        #expect(try await mac.stores.secret(for: mac.vault.id) == secretBefore)
        #expect(await mac.keyIsStored() == false)
        #expect(service.account.webDAVURL == "https://example.test/dav/" && !service.account.isEncrypted)
    }

    @Test func theCredentialsOfTheNewPlaceReplaceTheOldOnesOnlyWithTheSwitch() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await plainMac(old, newPlace: new)
        let newSecret = SyncSecret.webDAV(user: "other", password: "another-horse-battery")
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: newTarget(secret: newSecret), password: testVaultPassword, acknowledged: true)
        #expect(try await mac.stores.secret(for: mac.vault.id)?.identity == "tester")
        _ = try await mac.service.runConversion(prepared)
        #expect(try await mac.stores.secret(for: mac.vault.id) == newSecret)
        await mac.service.syncNow()
        #expect(mac.service.failure == nil)
    }
}
