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

    @Test func filesTheLastRunLeftForLaterMeanTheVaultIsNotACompleteCopy() async throws {
        let mac = try await base.plainMac(InMemoryRemoteServer(), newPlace: InMemoryRemoteServer())
        #expect(mac.service.conversionBlocker == nil)
        mac.service.deferredFiles = ["Ideas.md"]
        #expect(mac.service.conversionBlocker == .deferred)
        mac.service.clearState()
        #expect(mac.service.deferredFiles.isEmpty)
    }

    @Test func lockMetadataTheLastRunCouldNotTransferBlocksTheConversion() async throws {
        let mac = try await base.plainMac(InMemoryRemoteServer(), newPlace: InMemoryRemoteServer())
        mac.service.lockMetadataFailures = [".note62/locked.json"]
        #expect(mac.service.conversionBlocker == .lockMetadata)
        mac.service.clearState()
        #expect(mac.service.lockMetadataFailures.isEmpty && mac.service.conversionBlocker == .notSynchronized)
    }

    @Test func progressOfAnEarlierConversionAndOldNumbersDoNotCountForTheNextOne() async throws {
        let mac = try await base.plainMac(InMemoryRemoteServer(), newPlace: InMemoryRemoteServer())
        let service = mac.service
        service.conversion = SyncConversionProgress(phase: .checking)
        service.conversionRunID = 3
        service.conversionSequence = 0
        let report = VaultConversion.Progress(phase: .uploading, handled: 2, total: 5)

        service.report(report, sequence: 1, run: 2)
        #expect(service.conversion?.phase == .checking)
        service.report(report, sequence: 1, run: 3)
        #expect(service.conversion == SyncConversionProgress(phase: .uploading, handled: 2, total: 5))
        // The same number again (or an older one) of the same run is late.
        service.report(VaultConversion.Progress(phase: .verifying), sequence: 1, run: 3)
        #expect(service.conversion?.phase == .uploading)
    }

    @Test func aRepeatedConversionStartsItsNumbersAgain() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        mac.backend.adapterHooks.setFault { operation, _ in operation == "write" ? .networkBefore : nil }
        let first = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        await #expect(throws: SyncConversionError.self) { _ = try await mac.service.runConversion(first) }
        mac.backend.adapterHooks.setFault(nil)
        mac.service.conversionSequence = 500  // what an earlier run left

        let second = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        _ = try await mac.service.runConversion(second)
        // The numbers of the second run began again, so its reports were taken (it ends at its own highest).
        #expect(mac.service.conversionSequence < 500)
    }

    @Test func credentialsThatChangeWhileTheConversionIsPreparedStopIt() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let stores = mac.stores
        let vault = mac.vault.id
        let other = SyncSecret.webDAV(user: "other", password: "another-horse-battery")
        let once = FaultSwitch()
        // Another window saves other credentials while the synchronization before the conversion runs.
        mac.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list", once.write() == 1 { try? await stores.setSecret(other, for: vault) }
        }

        await #expect(throws: SyncConversionProblem.accountChanged) {
            _ = try await mac.service.prepareConversion(
                .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        }
        mac.backend.adapterHooks.setInterleave(nil)
        #expect(await new.paths().isEmpty)
    }

    private func s3(_ bucket: String, _ prefix: String, host: String = "s3.example.test") -> SyncAccount {
        SyncAccount(
            kind: .s3, s3Endpoint: "https://\(host)", s3Region: "eu", s3Bucket: bucket, s3Prefix: prefix)
    }

    private func dav(_ url: String) -> SyncAccount { SyncAccount(kind: .webDAV, webDAVURL: url) }

    @Test func placesAreComparedTheWayTheirStoresTellThemApart() {
        // The keys of S3 and the folders of a WebDAV server are case sensitive; the host and the bucket are not.
        #expect(!s3("data", "Notes").sharesPlace(with: s3("data", "notes")))
        #expect(!s3("data", "Notes/a").sharesPlace(with: s3("data", "notes")))
        #expect(s3("data", "Notes").sharesPlace(with: s3("DATA", "Notes")))
        #expect(s3("data", "Notes").sharesPlace(with: s3("data", "Notes/sub")))
        #expect(s3("data", "").sharesPlace(with: s3("data", "Notes")))
        #expect(!s3("data", "Notes").sharesPlace(with: s3("other", "Notes")))
        #expect(s3("data", "Notes").sharesPlace(with: s3("data", "Notes", host: "S3.EXAMPLE.test")))
        #expect(!dav("https://example.test/Notes/").sharesPlace(with: dav("https://example.test/notes/")))
        #expect(dav("https://EXAMPLE.test/Notes/").sharesPlace(with: dav("https://example.test/Notes/sub/")))
        #expect(!dav("https://example.test/a%20b/").sharesPlace(with: dav("https://example.test/a%20c/")))
        #expect(dav("https://example.test/a%20b/").sharesPlace(with: dav("https://example.test/a b/x/")))
    }

    @Test(arguments: [
        // (old, new, the same place)
        ("https://example.test/Notes%2520/", "https://example.test/Notes%20/", false),  // `%20` text and a space
        ("https://example.test/Notes%2520/", "https://example.test/Notes%2520/", true),
        ("https://example.test/Notes%20/", "https://example.test/Notes /", true),  // a written space is `%20`
        ("https://example.test/a%2Fb/", "https://example.test/a/b/", false),  // one name with a slash, two folders
        ("https://example.test/a%2Fb/", "https://example.test/a%2fb/", true),
        ("https://example.test/a%2Fb/", "https://example.test/a/", false),
        ("https://example.test/Notes", "https://example.test/Notes/", true),  // the trailing slash
        ("https://example.test/Notes/", "https://example.test/Notes/sub/", true),
        ("https://example.test/Notes/", "https://example.test/Notes2/", false),
        ("https://example.test/%C3%A1/", "https://example.test/á/", true),  // unicode, written and encoded
        ("https://example.test/%C3%A1/", "https://example.test/a%CC%81/", true),  // composed and decomposed
        ("https://example.test/%C3%A1/", "https://example.test/%C3%81/", false),
        ("https://EXAMPLE.test:443/x/", "https://example.test/x/", true),  // host and port as before
        ("https://example.test/x/", "https://example.test:8443/x/", false),
    ])
    func webDAVPlacesAreComparedByTheirDecodedFolders(old: String, new: String, same: Bool) {
        #expect(dav(old).sharesPlace(with: dav(new)) == same)
        #expect(dav(new).sharesPlace(with: dav(old)) == same)
    }

    /// A Mac with a small size limit, whose server holds `remoteOnly` (never downloaded here) and whose vault holds `local`.
    private func limitedMac(
        old: InMemoryRemoteServer, new: InMemoryRemoteServer, remoteOnly: [String], local: [String]
    ) async throws -> EncryptionClient {
        for path in remoteOnly { await old.put(path, Data(count: 2000)) }
        let mac = try EncryptionClient(server: old, files: ["Small.md": "# Small\n"], maximumFileSize: 1000)
        for path in local { try mac.folder.writeBytes(path, [UInt8](repeating: 1, count: 2000)) }
        mac.backend.place(new, at: base.newAddress)
        mac.service.start()
        await mac.begin()
        await mac.model.setEnabled(true)
        await mac.service.syncNow()
        return mac
    }

    @Test func aFileOverTheLimitThatIsOnlyOnTheOldServerIsReportedAsNotTransferred() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await limitedMac(old: old, new: new, remoteOnly: ["Remote.bin"], local: [])
        #expect(mac.service.skippedFiles == ["Remote.bin"])
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)

        let result = try await mac.service.runConversion(prepared)

        #expect(result.notTransferred == [NotTransferred(path: "Remote.bin", reason: .overSizeLimit)])
        #expect(await old.data("Remote.bin") != nil)
    }

    @Test func everyPhaseTheConversionLeavesOutFilesInIsInTheResultOncePerPath() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        // Over the limit only on the server, only here, and in both places (the same file once).
        await old.put("Both.bin", Data(count: 2000))
        let mac = try await limitedMac(
            old: old, new: new, remoteOnly: ["Remote.bin"], local: ["Local.bin", "Both.bin"])
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)

        let result = try await mac.service.runConversion(prepared)

        #expect(result.notTransferred.map(\.path).sorted() == ["Both.bin", "Local.bin", "Remote.bin"])
        #expect(Set(result.notTransferred.map(\.path)).count == result.notTransferred.count)
        #expect(result.fileCount == 1)  // only the small note was carried
    }

    @Test func credentialsChangedByAnotherWindowAfterThePreparationAreRefusedAndNothingIsWritten() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        let before = await old.snapshot
        // Another window saves other credentials, while the recovery key is on the screen.
        try await mac.stores.setSecret(.webDAV(user: "other", password: "another-horse-battery"), for: mac.vault.id)

        do {
            _ = try await mac.service.runConversion(prepared)
            Issue.record("the run should be refused")
        } catch let error as SyncConversionError {
            #expect(error.problem == .accountChanged && error.leftovers == 0)
        }
        #expect(await new.paths().isEmpty)
        #expect(await old.snapshot == before)
        #expect(try await mac.stores.secret(for: mac.vault.id)?.identity == "other")  // not put back by the conversion
        #expect(!mac.service.account.isEncrypted && mac.backend.interruptedConversion(vault: mac.vault.id) == nil)
    }

    @Test func headersChangedByAnotherWindowAfterThePreparationAreRefusedAndNothingIsWritten() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        try await mac.stores.setHeaderValues(["X-Test": "value"], for: mac.vault.id)

        await #expect(throws: SyncConversionError.self) { _ = try await mac.service.runConversion(prepared) }
        #expect(await new.paths().isEmpty)
        #expect(!mac.service.account.isEncrypted)
    }

    @Test func theSwitchOfTheSynchronizationIsPartOfTheIdentityToo() async throws {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let mac = try await base.plainMac(old, newPlace: new)
        let prepared = try await mac.service.prepareConversion(
            .encrypt, to: base.newTarget(), password: testVaultPassword, acknowledged: true)
        await mac.model.setEnabled(false)

        await #expect(throws: SyncConversionError.self) { _ = try await mac.service.runConversion(prepared) }
        #expect(await new.paths().isEmpty)
    }

    /// Every stored field of an account either decides the identity of the old place or is left out with a reason, and
    /// each one does what its list says: a field added to `SyncAccount` fails here until it is placed.
    @Test func everyFieldOfTheAccountIsInTheIdentityOrLeftOutWithAReason() {
        let labels = Set(Mirror(reflecting: SyncAccount()).children.compactMap(\.label))
        let placed = SyncAccount.identityFields.union(SyncAccount.nonIdentityFields.keys)
        #expect(labels == placed)
        #expect(SyncAccount.identityFields.isDisjoint(with: SyncAccount.nonIdentityFields.keys))
        #expect(SyncAccount.nonIdentityFields.values.allSatisfy { !$0.isEmpty })

        let changes: [String: (inout SyncAccount) -> Void] = [
            "kind": { $0.kind = .s3 }, "isEnabled": { $0.isEnabled.toggle() },
            "webDAVURL": { $0.webDAVURL += "x" }, "s3Endpoint": { $0.s3Endpoint += "x" },
            "s3Region": { $0.s3Region += "x" }, "s3Bucket": { $0.s3Bucket += "x" }, "s3Prefix": { $0.s3Prefix += "x" },
            "s3PathStyle": { $0.s3PathStyle.toggle() }, "customHeaderNames": { $0.customHeaderNames = ["X-A"] },
            "isEncrypted": { $0.isEncrypted.toggle() },
            "webDAVProfile": { $0.webDAVProfile = WebDAVServerProfile() },
            "s3Profile": { $0.s3Profile = S3ServerProfile() }, "protection": { $0.protection = .full },
            "testedAt": { $0.testedAt = Date() }, "recoveryKeyPending": { $0.recoveryKeyPending.toggle() },
            "initialDownloadPending": { $0.initialDownloadPending.toggle() },
        ]
        #expect(Set(changes.keys) == placed)
        for (field, change) in changes {
            var changed = SyncAccount()
            change(&changed)
            #expect(
                SyncAccount().sameIdentity(as: changed) == SyncAccount.nonIdentityFields.keys.contains(field),
                "\(field)")
        }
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
