import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
private struct Setup {
    let folder: TempFolder
    let support: TempFolder
    let vault: Vault
    let stores = InMemorySyncStores()
    let backend = MemorySyncBackend()
    let service: SyncService

    init() throws {
        folder = try TempFolder()
        support = try TempFolder()
        try folder.write("A.md", "# A\n")
        vault = try Vault.open(at: folder.url)
        service = SyncService(
            vault: vault,
            services: SyncServices(
                accounts: FileSyncAccountStore(applicationSupport: support.url), credentials: stores, backend: backend,
                schedule: SyncSchedule(debounce: .milliseconds(60), interval: .seconds(30))))
    }
}

@MainActor
@Suite struct SyncSettingsModelTests {
    @Test func theTestOfTheConnectionShowsTheProtectionTheProbeMeasured() async throws {
        let setup = try Setup()
        let model = SyncSettingsModel(service: setup.service)
        await model.load()
        #expect(!model.canTest)
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "pw"
        #expect(model.canTest)
        await model.test()
        #expect(model.testState == .passed(.full))
        // A change of the address makes the result stale.
        model.webDAVURL = "https://example.test/other/"
        #expect(model.testState == .idle)
    }

    @Test func aFailedTestIsReportedAndNothingIsStored() async throws {
        let setup = try Setup()
        let model = SyncSettingsModel(service: setup.service)
        await model.load()
        model.webDAVURL = "not a url"
        model.user = "tester"
        model.password = "pw"
        await model.test()
        #expect(model.testState == .failed(SyncFailure(kind: .notConfigured)))
        await model.setEnabled(true)
        #expect(!setup.service.isEnabled)
        #expect(try await setup.stores.secret(for: setup.vault.id) == nil)
    }

    @Test func turningItOnStoresTheAccountInAFileAndTheSecretOnlyInTheKeychain() async throws {
        let setup = try Setup()
        let model = SyncSettingsModel(service: setup.service)
        await model.load()
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester-name"
        model.password = "hunter2-very-secret"
        await model.setEnabled(true)
        #expect(setup.service.isEnabled)
        #expect(model.setupError == nil)
        #expect(
            try await setup.stores.secret(for: setup.vault.id)
                == .webDAV(user: "tester-name", password: "hunter2-very-secret"))
        #expect(model.password.isEmpty)
        #expect(model.hasStoredSecret)

        // Nothing of the credentials is in any file the app wrote.
        let enumerator = FileManager.default.enumerator(at: setup.support.url, includingPropertiesForKeys: nil)
        let written = (enumerator?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
        var files = 0
        for file in written {
            files += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("hunter2-very-secret"))
            #expect(!text.contains("tester-name"))
        }
        #expect(files >= 1)
        let stored = try #require(
            FileSyncAccountStore(applicationSupport: setup.support.url).load(vault: setup.vault.id))
        #expect(stored.isEnabled)
        #expect(stored.webDAVURL == "https://example.test/dav/")
        #expect(stored.isTested)

        // A new form (the app was restarted) shows the user name, not the password, and the saved state.
        let again = SyncSettingsModel(service: setup.service)
        await again.load()
        #expect(again.user == "tester-name")
        #expect(again.password.isEmpty)
        #expect(again.testState == .passed(.full))
        #expect(again.canTest)
        #expect(!again.hasChanges)
        setup.service.stop()
    }

    @Test func anAddressWithAPasswordInItIsRefusedAndNeverStored() async throws {
        let setup = try Setup()
        let model = SyncSettingsModel(service: setup.service)
        await model.load()
        model.webDAVURL = "https://jana:tajne-heslo-v-adrese@example.test/dav/"
        model.user = "jana"
        model.password = "x"
        #expect(!model.canTest)
        await model.setEnabled(true)
        #expect(!setup.service.isEnabled)
        let file = FileSyncAccountStore(applicationSupport: setup.support.url).load(vault: setup.vault.id)
        #expect(file == nil || file?.isTested == false)
        let enumerator = FileManager.default.enumerator(at: setup.support.url, includingPropertiesForKeys: nil)
        for url in (enumerator?.allObjects as? [URL] ?? []) where !url.hasDirectoryPath {
            #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("tajne-heslo-v-adrese"))
        }
        setup.service.stop()
    }

    @Test func s3NeedsTheEndpointBucketAndRegion() async throws {
        let setup = try Setup()
        let model = SyncSettingsModel(service: setup.service)
        await model.load()
        model.kind = .s3
        model.accessKeyID = "AKIA-TEST"
        model.secretKey = "s3-secret"
        #expect(!model.canTest)
        model.s3Endpoint = "https://s3.example.test"
        model.s3Region = "garage"
        model.s3Bucket = "notes"
        model.s3Prefix = "vault"
        #expect(model.canTest)
        await model.test()
        #expect(model.testState == .passed(.full))
        await model.apply(enable: false)
        let stored = setup.service.account
        #expect(stored.kind == .s3)
        #expect(stored.s3Bucket == "notes")
        #expect(!stored.isEnabled)
        #expect(
            try await setup.stores.secret(for: setup.vault.id)
                == .s3(accessKeyID: "AKIA-TEST", secretAccessKey: "s3-secret"))
    }

    @Test func aChangedAddressTurnsItOffUntilItIsTestedAgain() async throws {
        let setup = try Setup()
        let model = SyncSettingsModel(service: setup.service)
        await model.load()
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "pw"
        await model.setEnabled(true)
        #expect(setup.service.isEnabled)
        model.webDAVURL = "https://example.test/new/"
        #expect(model.hasChanges)
        await model.apply()
        // The test passed for the new address and the switch stays as it was.
        #expect(setup.service.isEnabled)
        #expect(setup.service.account.webDAVURL == "https://example.test/new/")
        // The stored password serves the test of the new address.
        #expect(model.canTest)
        await model.setEnabled(false)
        #expect(!setup.service.isEnabled)
        setup.service.stop()
    }

    @Test func removingTheCredentialsTurnsItOff() async throws {
        let setup = try Setup()
        let model = SyncSettingsModel(service: setup.service)
        await model.load()
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "pw"
        await model.setEnabled(true)
        try await setup.service.removeCredentials()
        #expect(!setup.service.isEnabled)
        #expect(try await setup.stores.secret(for: setup.vault.id) == nil)
        setup.service.stop()
    }
}
