import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// The word in the names of conflict copies comes from the language of the app.
@Suite struct ConflictCopyLanguageTests {
    @Test(arguments: [(TextLanguage.czech, "konflikt"), (.english, "conflict")])
    func theEngineOfAnAccountNamesCopiesInTheLanguageOfTheApp(language: TextLanguage, word: String) async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let vault = try Vault.open(at: folder.url)
        var account = SyncAccount(webDAVURL: "https://dav.example.test/")
        account.webDAVProfile = WebDAVServerProfile()
        account.testedAt = Date()
        let backend = LiveSyncBackend(
            credentials: InMemorySyncStores(), applicationSupport: support.url, deviceName: "Mac", language: language)
        let engine = try await backend.makeEngine(
            account: account, vault: vault, principal: "anna", allowMassDeletion: false,
            preparation: AdapterPreparation(account: account, vault: vault.id, keys: InMemoryVaultKeyStore()))
        let name = await engine.conflictCopyName(for: "Plan.md", counter: 1)
        #expect(name.hasPrefix("Plan (\(word) Mac "))
    }

    @Test func theAppPassesItsOwnLanguage() throws {
        let support = try TempFolder()
        let backend = LiveSyncBackend(
            credentials: InMemorySyncStores(), applicationSupport: support.url, deviceName: "Mac")
        #expect(backend.options.language == .ofApp)
        #expect(ACPRemoteOptions.ofApp.language == .ofApp)
    }
}
