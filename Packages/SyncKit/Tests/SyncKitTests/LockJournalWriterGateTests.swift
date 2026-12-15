import Foundation
import Testing
import VaultKit

@testable import SyncKit

// Lock journal: the app does not save a readable file while a lock of another device removes it.
extension LockJournalSyncTests {
    /// Records which paths were held when the store read or erased a file.
    actor HeldLog {
        var entries: [String] = []
        func add(_ entry: String) { entries.append(entry) }
    }

    @Test func theReadableFileIsHeldAgainstSavesWhileItIsErased() async throws {
        let mac = device("Mac")
        try await forgedLock("Keep.md", device: mac)
        let log = HeldLog()
        await mac.local.setBeforeOperation { store, operation in
            guard operation == "erase" || operation == "read" else { return }
            let held = await store.heldWriters
            await log.add("\(operation):\(held.sorted().joined(separator: ","))")
        }

        let report = try await mac.sync()
        #expect(report.lockErased == ["Keep.md"])
        let erases = await log.entries.filter { $0.hasPrefix("erase:") }
        #expect(erases == ["erase:Keep.md"])
        #expect(await mac.local.heldWriters.isEmpty)
    }

    @Test func anEditedFileIsHeldWhileItsEncryptedCopyIsMadeAndItIsErased() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "readable text\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        clock.advance(by: 10)
        await mac.local.put("Secret.md", "edited here\n")
        let log = HeldLog()
        await mac.local.setBeforeOperation { store, operation in
            guard operation == "erase" else { return }
            let held = await store.heldWriters
            await log.add("\(operation):\(held.sorted().joined(separator: ","))")
        }

        let report = try await mac.sync()
        #expect(report.conflicts.count == 1)
        #expect(await log.entries == ["erase:Secret.md"])
        #expect(await mac.local.heldWriters.isEmpty)
    }

    @Test func theVaultStoreRefusesASaveWhileTheFileIsHeld() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        let vault = try Vault.open(at: root)
        _ = try vault.writeNote("one\n", to: "Note.md")
        let store = VaultLocalStore(vault: vault)

        await store.holdWriters("Note.md")
        #expect(throws: VaultError.noteBeingLocked("Note.md")) { _ = try vault.writeNote("two\n", to: "Note.md") }
        await store.releaseWriters("Note.md")
        _ = try vault.writeNote("three\n", to: "Note.md")
        #expect(try vault.readNote(at: "Note.md") == "three\n")
    }

    @Test func aDownloadDoesNotReplaceAnAttachmentThatIsBeingProtected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        let vault = try Vault.open(at: root)
        let store = VaultLocalStore(vault: vault)
        #expect(try await store.write(Data("one".utf8), to: "pic.png", expectedHash: nil))

        vault.lockGate.begin(["pic.png"])
        await #expect(throws: VaultError.noteBeingLocked("pic.png")) {
            _ = try await store.write(
                Data("two".utf8), to: "pic.png", expectedHash: ContentHash.sha256Hex(Data("one".utf8)))
        }
        vault.lockGate.end(["pic.png"])
        #expect(try Data(contentsOf: root.appendingPathComponent("pic.png")) == Data("one".utf8))
    }

    @Test func aLateDownloadDoesNotBringBackAReadableFileBesideItsEncryptedTwin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        let vault = try Vault.open(at: root)
        // The attachment was protected here: only its encrypted twin is left.
        try vault.createFile(cipher, at: "pic.png.n62lock")
        let store = VaultLocalStore(vault: vault)

        await #expect(throws: VaultError.noteBeingLocked("pic.png")) {
            _ = try await store.write(Data("readable".utf8), to: "pic.png", expectedHash: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("pic.png").path))
        // A file without an encrypted twin is written as before.
        #expect(try await store.write(Data("other".utf8), to: "other.png", expectedHash: nil))
    }

    @Test func anUnlockFinishedOnAnotherDeviceBringsTheReadableFileInTheSameRun() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        let vault = try Vault.open(at: root)
        try vault.createFile(cipher, at: "Secret.md.n62lock")
        let mac = SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: InMemorySyncAdapter(server: server),
            storage: InMemoryStateStorage(), options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        try await mac.sync()
        let phone = device("Phone", journal: false)
        try await phone.sync()
        // The phone unlocks the note for good: the twin goes, the readable note takes its place.
        await phone.local.remove("Secret.md.n62lock")
        await phone.local.put("Secret.md", "readable again\n")
        clock.advance(by: 10)
        try await phone.sync()

        try await mac.sync()
        let secret = root.appendingPathComponent("Secret.md")
        #expect(try String(contentsOf: secret, encoding: .utf8) == "readable again\n")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Secret.md.n62lock").path))
    }
}
