import Foundation
import Testing

@testable import VaultKit

/// All tests that replace the `link` hook run in this serialized suite so they cannot disturb each other.
@Suite(.serialized) struct ManifestCreationTests {
    private func withoutHardLinks<T>(_ body: () throws -> T) rethrows -> T {
        AtomicFile.linkHook.set { _, _ in
            errno = EOPNOTSUPP
            return -1
        }
        defer { AtomicFile.linkHook.set(nil) }
        return try body()
    }

    @Test func concurrentOpensWithoutHardLinksAgreeAndNeverSeeAPartialManifest() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let url = folder.url
        let results = ResultBox()
        withoutHardLinks {
            DispatchQueue.concurrentPerform(iterations: 32) { _ in
                do {
                    results.add(id: try Vault.open(at: url).id)
                } catch {
                    results.add(error: "\(error)")
                }
            }
        }
        #expect(results.errors.isEmpty, "\(results.errors)")
        #expect(results.ids.count == 32)
        #expect(Set(results.ids).count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(".note62")).sorted()
        #expect(names == ["vault.json"])  // lock and temporary files are gone
    }

    @Test func staleLockFromACrashedCreatorIsTakenOver() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(".note62/vault.json.lock", "")
        let old = Date().addingTimeInterval(-(AtomicFile.staleLockAge + 30))
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: folder.path(".note62/vault.json.lock"))
        let vault = try withoutHardLinks { try Vault.open(at: folder.url) }
        #expect(folder.exists(".note62/vault.json"))
        #expect(!folder.exists(".note62/vault.json.lock"))
        #expect(try Vault.open(at: folder.url).id == vault.id)
    }

    @Test func manifestPublishedWhileWaitingForTheLockIsAdopted() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.mkdir(".note62")
        let id = UUID()
        let manifest = "{\"vaultID\":\"\(id.uuidString)\",\"formatVersion\":1,\"name\":\"Other\"}\n"
        let url = folder.url
        let holding = DispatchSemaphore(value: 0)
        // Another creator holds the creation lock, writes the manifest and only then lets go.
        Thread {
            try? AtomicFile.withLock(at: url.path + "/.note62/vault.json.lock") {
                holding.signal()
                Thread.sleep(forTimeInterval: 0.2)
                try? Data(manifest.utf8).write(to: url.appendingPathComponent(".note62/vault.json"))
            }
        }.start()
        holding.wait()
        let vault = try withoutHardLinks { try Vault.open(at: folder.url) }
        #expect(vault.id == id)
    }

    @Test func readerRetriesAnEmptyManifestBeforeGivingUp() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(".note62/vault.json", "")
        let id = UUID()
        let manifest = "{\"vaultID\":\"\(id.uuidString)\",\"formatVersion\":1,\"name\":\"Late\"}\n"
        let url = folder.url
        Thread {
            Thread.sleep(forTimeInterval: 0.15)
            try? Data(manifest.utf8).write(to: url.appendingPathComponent(".note62/vault.json"))
        }.start()
        #expect(try Vault.open(at: folder.url).id == id)
    }

    @Test func permanentlyBrokenManifestStillFailsAfterTheRetries() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(".note62/vault.json", "{")
        #expect(throws: VaultError.self) { try Vault.open(at: folder.url) }
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedIDs: [UUID] = []
    private var storedErrors: [String] = []

    func add(id: UUID) {
        lock.lock()
        storedIDs.append(id)
        lock.unlock()
    }

    func add(error: String) {
        lock.lock()
        storedErrors.append(error)
        lock.unlock()
    }

    var ids: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return storedIDs
    }

    var errors: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedErrors
    }
}
