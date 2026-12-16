import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// What a conversion removes and what it sends where (issue #631): only its own objects, no stored credentials to
/// another server, and the notice of a conversion the app did not survive.
@MainActor
@Suite struct SyncConversionSafetyTests {
    private let base = SyncConversionTests()

    // MARK: What is not ours is never removed

    @Test func aPlaceThatFilledUpBetweenThePreparationAndTheRunKeepsItsDataAndTheAccountStays() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        // Another Mac converted its vault to the same place meanwhile.
        _ = try await VaultEncryption.create(
            on: InMemorySyncAdapter(server: new), password: otherVaultPassword, configuration: fastEncryption)
        await new.put("n62-other-mac", "its data\n")
        let before = await new.snapshot

        do {
            _ = try await mac.service.runConversion(prepared)
            Issue.record("the conversion should fail")
        } catch let error as SyncConversionError {
            #expect(error.problem == .targetNotEmpty && error.leftovers == 0)
        }
        #expect(await new.snapshot == before)
        #expect(!mac.service.account.isEncrypted && mac.service.account.webDAVURL == "https://example.test/dav/")
        #expect(await mac.keyIsStored() == false)
    }

    @Test func aReadablePlaceThatFilledUpMeanwhileIsNotCleaned() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.encryptedMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .decrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        await new.put("Their note.md", "theirs\n")
        let before = await new.snapshot

        await #expect(throws: SyncConversionError.self) { _ = try await mac.service.runConversion(prepared) }
        #expect(await new.snapshot == before)
        #expect(mac.service.account.isEncrypted)
        #expect(await mac.keyIsStored())
    }

    @Test func aNewAddressThatTurnsOutToBeTheOldPlaceIsStoppedAndTheOldPlaceIsUntouched() async throws {
        for direction in [EncryptionConversion.encrypt, .decrypt] {
            let old = InMemoryRemoteServer()
            let new = InMemoryRemoteServer()
            let mac =
                direction == .encrypt
                ? try await base.plainMac(old, newPlace: new) : try await base.encryptedMac(old, newPlace: new)
            let before = await old.snapshot
            let prepared = try await mac.service.prepareConversion(
                direction, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
            // The address leads to the old folder after all (another name for it).
            mac.backend.place(old, at: base.newAddress)

            do {
                _ = try await mac.service.runConversion(prepared)
                Issue.record("the conversion should be stopped")
            } catch let error as SyncConversionError {
                #expect(error.problem == .samePlace)
                #expect(error.leftovers == 0)
            }
            #expect(await old.snapshot == before)
            #expect(mac.service.account.webDAVURL == "https://example.test/dav/")
        }
    }

    // MARK: Credentials go only to the server they belong to

    @Test func theStoredCredentialsAreNotSentToAnotherServer() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let elsewhere = "https://other.example/dav/"
        mac.backend.place(new, at: elsewhere)

        await #expect(throws: SyncConversionProblem.credentialsRequired) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: base.newTarget(elsewhere), password: testVaultPassword, acknowledged: true)
        }
        let typed = SyncSecret.webDAV(user: "other", password: "another-horse-battery")
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(elsewhere, secret: typed), password: testVaultPassword, acknowledged: true)
        _ = try await mac.service.runConversion(prepared)
        #expect(mac.service.account.webDAVURL == elsewhere && mac.service.account.customHeaderNames.isEmpty)
    }

    @Test func credentialsMeantForHttpsAreNotSentOverHttp() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        mac.backend.place(new, at: "http://example.test/new/")

        await #expect(throws: SyncConversionProblem.credentialsRequired) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: base.newTarget("http://example.test/new/"), password: testVaultPassword,
                acknowledged: true)
        }
    }

    @Test func settingsThatChangedSinceThePreparationRefuseTheRun() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        var changed = mac.service.account
        changed.customHeaderNames = ["X-Test"]
        try await mac.service.save(changed, secret: nil, headerValues: ["X-Test": "value"])

        do {
            _ = try await mac.service.runConversion(prepared)
            Issue.record("the run should be refused")
        } catch let error as SyncConversionError {
            #expect(error.problem == .accountChanged)
        }
        #expect(await new.paths().isEmpty)
        #expect(!mac.service.account.isEncrypted)
    }

    private final class FaultSwitch: @unchecked Sendable {
        private let lock = NSLock()
        private var writes = 0
        func write() -> Int {
            lock.withLock {
                writes += 1; return writes
            }
        }
        var failedAlready: Bool { lock.withLock { writes >= 3 } }
    }

    @Test func aNoticeStaysWhenSomethingCouldNotBeRemovedFromTheNewPlace() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        let faults = FaultSwitch()
        // The third write fails, and then the new place refuses to delete what was written.
        mac.backend.adapterHooks.setFault { operation, _ in
            if operation == "write", faults.write() == 3 { return .networkBefore }
            if operation == "delete", faults.failedAlready { return .networkBefore }
            return nil
        }

        do {
            _ = try await mac.service.runConversion(prepared)
            Issue.record("the conversion should fail")
        } catch let error as SyncConversionError {
            #expect(error.leftovers > 0)
        }
        mac.backend.adapterHooks.setFault(nil)
        #expect(mac.backend.interruptedConversion(vault: mac.vault.id) != nil)
        #expect(!mac.service.account.isEncrypted)
    }

    // MARK: A conversion that the app did not survive

    @Test func anInterruptedConversionIsToldAtTheNextStartAndTheNoticeGoesWhenItEndsWell() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        #expect(mac.service.interruptedConversion == nil)
        mac.backend.saveConversionNotice(
            InterruptedConversion(direction: .encrypt, address: base.newAddress, date: Date()), vault: mac.vault.id)

        let restarted = mac.restarted().service
        #expect(restarted.interruptedConversion?.address == base.newAddress)
        restarted.dismissInterruptedConversion()
        #expect(restarted.interruptedConversion == nil && mac.restarted().service.interruptedConversion == nil)

        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        _ = try await mac.service.runConversion(prepared)
        #expect(mac.backend.interruptedConversion(vault: mac.vault.id) == nil)
    }

    @Test func aFailedConversionLeavesNoNotice() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        mac.backend.adapterHooks.setFault { operation, _ in operation == "write" ? .networkBefore : nil }
        await #expect(throws: SyncConversionError.self) { _ = try await mac.service.runConversion(prepared) }
        mac.backend.adapterHooks.setFault(nil)
        #expect(mac.backend.interruptedConversion(vault: mac.vault.id) == nil)
    }
}
