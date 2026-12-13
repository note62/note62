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
                keys: InMemoryVaultKeyStore(),
                schedule: SyncSchedule(debounce: .milliseconds(60), interval: .seconds(30))))
    }

    func filledModel() async -> SyncSettingsModel {
        let model = SyncSettingsModel(service: service)
        await model.load()
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "pw"
        return model
    }

    /// The text of every file the account leaves on the disk.
    func savedFiles() throws -> String {
        let files = FileManager.default.enumerator(at: support.url, includingPropertiesForKeys: nil)
        var text = ""
        while let file = files?.nextObject() as? URL {
            if let data = try? Data(contentsOf: file) { text += (String(bytes: data, encoding: .utf8) ?? "") }
        }
        return text
    }
}

@MainActor
@Suite struct SyncHeadersTests {
    @Test func aForbiddenNameIsRefusedBeforeAnythingIsSent() async throws {
        let setup = try Setup()
        let model = await setup.filledModel()
        model.addHeader()
        model.headers[0].name = "Authorization"
        model.headers[0].value = "Bearer abc"
        #expect(model.headerProblem == .forbiddenName("Authorization"))
        #expect(!model.canTest)
        model.headers[0].name = "X-Proxy-Token"
        #expect(model.headerProblem == nil)
        #expect(model.canTest)
    }

    @Test func aTestPassesTheTypedValuesToTheProbe() async throws {
        let setup = try Setup()
        let model = await setup.filledModel()
        model.addHeader()
        model.headers[0].name = "X-Proxy-Token"
        model.headers[0].value = "secret-value"
        await model.test()
        #expect(model.testState == .passed(.full))
        #expect(setup.backend.probedHeaders.value == ["X-Proxy-Token": "secret-value"])
    }

    @Test func theValuesGoToTheKeychainAndTheNamesToTheAccount() async throws {
        let setup = try Setup()
        let model = await setup.filledModel()
        model.addHeader()
        model.headers[0].name = "X-Proxy-Token"
        model.headers[0].value = "secret-value"
        await model.apply(enable: true)
        #expect(model.setupError == nil)
        #expect(setup.service.account.customHeaderNames == ["X-Proxy-Token"])
        #expect(try await setup.stores.headerValues(for: setup.vault.id) == ["X-Proxy-Token": "secret-value"])
        #expect(!(try setup.savedFiles().contains("secret-value")))
        #expect(try setup.savedFiles().contains("X-Proxy-Token"))
        // The form forgets the typed value, the stored one stays.
        #expect(model.headers.map(\.value) == [""])
        setup.service.stop()
    }

    @Test func aStoredValueIsUsedWhenOnlyTheNameIsKept() async throws {
        let setup = try Setup()
        let first = await setup.filledModel()
        first.addHeader()
        first.headers[0].name = "X-Proxy-Token"
        first.headers[0].value = "secret-value"
        await first.apply(enable: false)
        #expect(first.setupError == nil)
        let again = SyncSettingsModel(service: setup.service)
        await again.load()
        #expect(again.headers.map(\.name) == ["X-Proxy-Token"])
        #expect(again.headers.map(\.value) == [""])
        await again.test()
        #expect(setup.backend.probedHeaders.value == ["X-Proxy-Token": "secret-value"])
    }

    @Test func removingTheCredentialsRemovesTheHeaderValues() async throws {
        let setup = try Setup()
        let model = await setup.filledModel()
        model.addHeader()
        model.headers[0].name = "X-Proxy-Token"
        model.headers[0].value = "secret-value"
        await model.apply(enable: false)
        try await setup.service.removeCredentials()
        #expect(try await setup.stores.headerValues(for: setup.vault.id).isEmpty)
        #expect(setup.service.account.customHeaderNames.isEmpty)
    }

    @Test func theValuesAreNotInTheTextOfAFailureOrADescription() async throws {
        let setup = try Setup()
        let model = await setup.filledModel()
        model.addHeader()
        model.headers[0].name = "X-Proxy-Token"
        model.headers[0].value = "secret-value"
        model.webDAVURL = "not a url"
        await model.test()
        #expect(!String(describing: model.testState).contains("secret-value"))
        #expect(!String(describing: setup.service.account).contains("secret-value"))
        #expect(!String(reflecting: SyncSetupError.header(.forbiddenName("Host"))).contains("secret-value"))
    }

    @Test func anOldAccountFileWithoutHeadersStillLoads() throws {
        let support = try TempFolder()
        let vault = UUID()
        let store = FileSyncAccountStore(applicationSupport: support.url)
        try store.save(SyncAccount(), vault: vault)
        let file = VaultSupportFolders.sync(applicationSupport: support.url, vaultID: vault)
            .appendingPathComponent("account.json")
        var json = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json.removeValue(forKey: "customHeaderNames")
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(store.load(vault: vault)?.customHeaderNames == [])
    }
}
