import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// A Mac that synchronizes with `note62d` without encryption while the owner of the server turns the encrypted
/// transport on (ADR 0008, point 7): the Mac asks for the password of the vault and goes on with the same account.
@MainActor
@Suite struct SyncTransportConversionTests {
    private let files = [
        "A.md": "# A\nfirst\n", "Folder/B.md": "# B\nsecond\n", "C.md": "# C\nthird\n", "Folder/Deep/D.md": "# D\n",
    ]

    private func synchronizedPlain() async throws -> ConversionClient {
        let client = try ConversionClient(files: files)
        client.service.start()
        await client.startPlainSynchronization()
        await client.service.syncNow()
        #expect(client.service.failure == nil)
        #expect(await client.server.paths().sorted() == files.keys.sorted())
        return client
    }

    @Test func aPlainAccountAsksForThePasswordAndKeepsItsCredentials() async throws {
        let client = try await synchronizedPlain()
        let before = await client.server.snapshot
        let account = client.service.account
        try client.face.switchOn(password: testVaultPassword)

        await client.service.syncNow()
        #expect(client.service.failure?.kind == .passwordRequired)
        #expect(client.model.encryptionStep == .idle)
        // Nothing moved: neither side changed, and no key is stored.
        #expect(await client.server.snapshot == before)
        #expect(client.text("A.md") == files["A.md"])
        #expect(try await client.keys.loadKey(account: client.vault.id.uuidString.lowercased()) == nil)

        client.model.encryptionPassword = otherVaultPassword
        await client.model.unlock()
        #expect(client.model.setupError == .encryption(.wrongPassword))
        #expect(!client.service.isEncrypted)
        #expect(await client.server.snapshot == before)

        client.model.encryptionPassword = testVaultPassword
        await client.model.unlock()
        #expect(client.model.setupError == nil)
        #expect(client.service.isEncrypted && client.service.isEnabled)
        // The connection and the credentials of the account are the ones it had.
        #expect(client.service.account.webDAVURL == account.webDAVURL)
        #expect(client.service.account.customHeaderNames == account.customHeaderNames)
    }

    @Test func theConversionLosesNothingDuplicatesNothingAndTransfersOnlyWhatChanged() async throws {
        let client = try await synchronizedPlain()
        // Changes made while the server was switched over: on this Mac and on the server (another device).
        try client.folder.write("A.md", "# A\nedited on the Mac\n")
        try client.folder.write("New on the Mac.md", "# New\n")
        await client.server.put("C.md", "# C\nedited elsewhere\n")
        await client.server.put("New on the server.md", "# Server\n")
        try client.face.switchOn(password: testVaultPassword)
        client.traffic.clear()

        await client.service.syncNow()
        #expect(client.service.failure?.kind == .passwordRequired)
        client.model.encryptionPassword = testVaultPassword
        await client.model.unlock()
        #expect(client.model.setupError == nil)
        await client.service.syncNow()
        #expect(client.service.failure == nil)

        // Both sides hold the same files, with every change, and nothing is a conflict copy.
        let expected = [
            "A.md": "# A\nedited on the Mac\n", "Folder/B.md": files["Folder/B.md"]!,
            "C.md": "# C\nedited elsewhere\n", "Folder/Deep/D.md": files["Folder/Deep/D.md"]!,
            "New on the Mac.md": "# New\n", "New on the server.md": "# Server\n",
        ]
        #expect(await client.server.paths() == expected.keys.sorted())
        for (path, text) in expected {
            #expect(await client.server.text(path) == text, "\(path) on the server")
            #expect(client.text(path) == text, "\(path) on the Mac")
        }
        #expect(client.service.openConflicts == 0)
        #expect(client.service.lastReport?.conflicts.isEmpty != false)
        // Only the changed files crossed: what did not change was not read again, and nothing was written twice.
        #expect(client.traffic.paths("read") == ["C.md", "New on the server.md"])
        #expect(client.traffic.paths("write") == ["A.md", "New on the Mac.md"])
        #expect(client.traffic.paths("delete") == [])
    }

    @Test func anUntouchedConversionTransfersNothing() async throws {
        let client = try await synchronizedPlain()
        try client.face.switchOn(password: testVaultPassword)
        client.traffic.clear()
        await client.service.syncNow()
        client.model.encryptionPassword = testVaultPassword
        await client.model.unlock()
        #expect(client.model.setupError == nil)
        await client.service.syncNow()
        #expect(client.service.failure == nil)
        #expect(client.traffic.paths("read") == [])
        #expect(client.traffic.paths("write") == [])
        #expect(client.traffic.paths("delete") == [])
        #expect(await client.server.paths().sorted() == files.keys.sorted())
        for (path, text) in files { #expect(client.text(path) == text) }
    }

    @Test func aFileDeletedOnTheServerMeanwhileLosesNothingAndMakesNoConflict() async throws {
        let client = try await synchronizedPlain()
        await client.server.remove("C.md")
        try client.face.switchOn(password: testVaultPassword)
        await client.service.syncNow()
        client.model.encryptionPassword = testVaultPassword
        await client.model.unlock()
        #expect(client.model.setupError == nil)
        await client.service.syncNow()
        #expect(client.service.failure == nil)
        // The recorded state is not trusted when the server lacks a file it knows (it may be another store): the
        // contents are compared as before the conversion existed. The file is not deleted here, it goes back up.
        #expect(client.text("C.md") == files["C.md"])
        #expect(await client.server.text("C.md") == files["C.md"])
        #expect(await client.server.paths().sorted() == files.keys.sorted())
        #expect(client.service.openConflicts == 0)
        #expect(client.traffic.paths("delete") == [])
    }

    @Test func aServerThatStopsBeingEncryptedIsNotGivenReadableFiles() async throws {
        let client = try await synchronizedPlain()
        try client.face.switchOn(password: testVaultPassword)
        await client.service.syncNow()
        client.model.encryptionPassword = testVaultPassword
        await client.model.unlock()
        #expect(client.model.setupError == nil)
        await client.service.syncNow()
        #expect(client.service.isEncrypted && client.service.failure == nil)

        // `note62d encryption disable`: the same files, readable again, no header.
        client.face.switchOff()
        try client.folder.write("A.md", "# A\nedited after the encryption was turned off\n")
        let before = await client.server.snapshot
        client.traffic.clear()
        await client.service.syncNow()
        #expect(client.service.failure?.kind == .serverNotEncrypted)
        #expect(client.service.isEncrypted)

        // The form does not offer a new vault on a server that holds files, and nothing is written to it.
        client.model.encryptionPassword = testVaultPassword
        await client.model.unlock()
        #expect(client.model.setupError == .encryption(.serverNotEncrypted))
        #expect(client.model.encryptionStep == .idle)
        await client.model.createVault()
        #expect(client.model.setupError == .encryption(.serverNotEmpty))
        #expect(await client.server.snapshot == before)
        #expect(client.traffic.paths("write") == [])
        #expect(client.traffic.paths("delete") == [])
        // The notes of this Mac are as they were.
        #expect(client.text("A.md") == "# A\nedited after the encryption was turned off\n")
    }
}
