import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

/// The lock journal over an encrypted vault: the same transition as without encryption, and the server sees only
/// tokens and ciphertext (no journal name, no record, no acknowledgement of a device).
@Suite struct EncryptedLockJournalTests {
    let clock = TestClock()
    let key: LockJournalSyncTests.ThrowAwayKey

    init() throws { key = try LockJournalSyncTests.ThrowAwayKey() }

    private func support(_ device: String) -> SyncLockSupport {
        let kid = key.kid
        return SyncLockSupport(
            deviceID: device, encrypt: { Data("ENC:".utf8) + Data($0.reversed()) }, hasKey: { $0 == kid })
    }

    private func device(_ name: String, adapter: any SyncAdapter) -> TestDevice {
        TestDevice(name, clock: clock, adapter: adapter, hooks: AdapterHooks(), lock: support(name.lowercased()))
    }

    private func isToken(_ path: String) -> Bool {
        path.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F || byte == 0x2F
        }
    }

    @Test func aLockOnOneDeviceReachesTheOtherThroughTheEncryptedJournal() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let opened = try await openVault(on: server)
        let phone = device("Phone", adapter: created.adapter)
        let mac = device("Mac", adapter: opened.adapter)
        await phone.local.put("Tajné/Plán.md", "one\n")
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.text("Tajné/Plán.md") == "one\n")

        // The phone locks the note in place: the record first, then the encrypted file replaces the readable one.
        let record = try LockJournalRecord.transition(
            .lock, items: [.init(from: "Tajné/Plán.md", to: "Tajné/Plán.md.n62lock", mode: .inPlace)],
            device: "phone", time: Date(timeIntervalSince1970: clock.now))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        await phone.local.put(record.relativePath, try encoder.encode(record))
        clock.advance(by: 10)
        await phone.local.put("Tajné/Plán.md.n62lock", key.cipher)
        await phone.local.remove("Tajné/Plán.md")
        try await phone.sync()

        let report = try await mac.sync()
        #expect(report.lockErased == ["Tajné/Plán.md"])
        #expect(report.deletedLocal.isEmpty && report.failed.isEmpty && report.lockJournalFailures.isEmpty)
        #expect(await mac.local.data("Tajné/Plán.md") == nil)
        #expect(await mac.local.data("Tajné/Plán.md.n62lock") == key.cipher)
        #expect(await mac.local.trashed.isEmpty)
        let ack = try #require(await mac.local.data(LockJournalAcks.path(device: "mac")))
        #expect(LockJournalAcks.processed(in: ack, device: "mac").contains(record.id))

        // What the server holds: tokens as names, ciphertext as content, nothing of the journal in the clear.
        let stored = await storedFiles(server)
        #expect(stored.count >= 4)  // the note's twin, the record and two acknowledgements
        for (path, data) in stored {
            #expect(isToken(path), "\(path)")
            // Each name stays within what a file system takes.
            #expect(path.split(separator: "/").allSatisfy { $0.utf8.count <= 255 }, "\(path)")
            for word in ["Tajné", "Plán", "lock-journal", "n62lock", "acks", "transition", record.id, "phone"] {
                #expect(!path.contains(word), "\(path)")
                #expect(data.range(of: Data(word.utf8)) == nil, "\(path) holds \(word)")
            }
        }
    }

    @Test func aClientWithoutTheKeyNeitherWritesNorReadsTheJournal() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let phone = device("Phone", adapter: created.adapter)
        await phone.local.put("a.md", "one\n")
        try await phone.sync()
        let before = await server.snapshot
        let plain = device("Plain", adapter: PlaintextGuardAdapter(InMemorySyncAdapter(server: server)))
        await plain.local.put("b.md", "two\n")
        await #expect(throws: VaultEncryptionError.remoteIsEncrypted) { try await plain.sync() }
        #expect(await server.snapshot == before)
        let local = await plain.local.paths()
        #expect(!local.contains { $0.hasPrefix(".note62/") && !$0.hasSuffix("b.md") })
        #expect(await plain.local.data(LockJournalAcks.path(device: "plain")) == nil)
    }
}
