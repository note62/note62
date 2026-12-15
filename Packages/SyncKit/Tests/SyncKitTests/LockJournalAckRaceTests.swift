import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

// Lock journal: the acknowledgement of a synchronization keeps what was written while it ran.
extension LockJournalSyncTests {
    @Test func theAcknowledgementKeepsTheProgressOfARecordWrittenDuringTheSynchronization() async throws {
        let mac = device("Mac")
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        let ack = LockJournalAcks.path(device: "mac")
        #expect(await mac.local.files[ack] != nil)

        // A rename on this device finishes after the scan of the run: its record and the stamps of the pass that
        // applied it are in the vault before the acknowledgement is read.
        let id = UUID().uuidString.lowercased()
        let record = """
            {"version":1,"id":"\(id)","kind":"rewrite","time":"2027-01-15T08:00:00Z","device":"mac",\
            "rewrites":[{"from":"A.md","to":"B.md"}]}
            """
        let progress = """
            {"version":1,"device":"mac","processed":[],"rewriteProgress":{"\(id)":{"n.md.n62lock":"stamp"}}}
            """
        let injected = Injected()
        await mac.local.setBeforeOperation { store, operation in
            if operation == "scan" {
                injected.arm()
            } else if injected.fire() {
                await store.put(".note62/lock-journal/20270115T080000Z-mac-\(id).json", Data(record.utf8))
                await store.put(ack, Data(progress.utf8))
            }
        }
        try await mac.sync()
        await mac.local.setBeforeOperation(nil)

        #expect(injected.fired)
        let data = try #require(await mac.local.files[ack]?.data)
        #expect(LockJournalAcks.mentioned(in: data, device: "mac").contains(id))
    }
}

// Lock journal: a record file that cannot be read does not lose its entries in the acknowledgement.
extension LockJournalSyncTests {
    @Test func theAcknowledgementKeepsTheProgressOfARecordThatCannotBeRead() async throws {
        let mac = device("Mac")
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        let ack = LockJournalAcks.path(device: "mac")
        let id = UUID().uuidString.lowercased()
        let progress = """
            {"version":1,"device":"mac","processed":[],"rewriteProgress":{"\(id)":{"n.md.n62lock":"stamp"}}}
            """
        // The record is there, but its file cannot be read right now (it is being written, a damaged copy).
        await mac.local.put(".note62/lock-journal/20270115T080000Z-mac-\(id).json", Data("{\"version\":1,".utf8))
        await mac.local.put(ack, Data(progress.utf8))
        try await mac.sync()

        let data = try #require(await mac.local.files[ack]?.data)
        #expect(LockJournalAcks.mentioned(in: data, device: "mac").contains(id))
    }
}

/// Fires once, at the first operation after a scan.
private final class Injected: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var done = false
    var fired: Bool { lock.withLock { done } }
    func arm() { lock.withLock { if !done { armed = true } } }
    func fire() -> Bool {
        lock.withLock {
            guard armed, !done else { return false }
            done = true
            return true
        }
    }
}

// Lock journal: a readable file is removed for good only with the content that was kept.
extension LockJournalSyncTests {
    @Test func aSaveRightBeforeTheErasureIsKept() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "readable text\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()

        // The editor saves after the last check of the synchronization, right before the file is removed.
        await mac.local.setBeforeOperation { store, operation in
            if operation == "erase" { await store.put("Secret.md", "saved meanwhile\n") }
        }
        let report = try await mac.sync()
        await mac.local.setBeforeOperation(nil)

        #expect(await mac.local.text("Secret.md") == "saved meanwhile\n")
        #expect(report.lockErased.isEmpty)
        #expect(await mac.local.erased.isEmpty)
    }

    @Test func theVaultStoreErasesOnlyTheContentItWasGiven() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("erase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VaultLocalStore(vault: try Vault.open(at: directory), syncsLockJournal: true)
        #expect(try await store.write(Data("old\n".utf8), to: "a.md", expectedHash: nil))
        let old = ContentHash.sha256Hex(Data("old\n".utf8))
        #expect(try await store.write(Data("new\n".utf8), to: "a.md", expectedHash: old))

        #expect(try await store.erase("a.md", ifContentHash: old) == false)
        #expect(try await store.read("a.md") == Data("new\n".utf8))
        #expect(try await store.erase("a.md", ifContentHash: ContentHash.sha256Hex(Data("new\n".utf8))))
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(left.filter { !$0.hasPrefix(".note62") }.isEmpty, "nothing is left aside")
    }

    /// A name that fits the limit of a name (255 bytes) is erased however long it is: the name it is moved aside
    /// under does not grow with it.
    @Test func theVaultStoreErasesAFileWithALongName() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("erase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VaultLocalStore(vault: try Vault.open(at: directory), syncsLockJournal: true)
        let name = String(repeating: "n", count: 217) + ".md"
        #expect(try await store.write(Data("text\n".utf8), to: name, expectedHash: nil))

        #expect(try await store.erase(name, ifContentHash: ContentHash.sha256Hex(Data("text\n".utf8))))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path))
    }
}
