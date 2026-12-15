import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Permanent decryption of a protected attachment and a write (a download) that runs at the same time.
@MainActor
@Suite struct ProtectedAttachmentsDecryptGateTests {
    nonisolated private static func block(_ semaphore: DispatchSemaphore) { semaphore.wait() }

    @Test func aWriteThatRunsWhenTheDecryptionStartsIsFinishedFirstAndItsRevisionKept() async throws {
        let folder = try TempFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.locks.unlock(password: "pw")
        let key = try session.locks.publicKey()
        let lockSession = try #require(session.locks.session)
        let vault = session.vault
        let path = "attachments/pic.png.n62lock"
        try folder.writeBytes(path, Array(try LockedFile.encrypt(Data("old".utf8), to: key)))
        let newer = try LockedFile.encrypt(Data("newer".utf8), to: key)
        let url = try vault.url(for: path)

        // A download of a newer revision is running (it holds the gate) when the decryption starts.
        let started = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        let writer = Thread {
            try? vault.lockGate.write(to: path) {
                started.signal()
                finish.wait()
                try newer.write(to: url, options: .atomic)
            }
        }
        writer.start()
        await Task.detached { Self.block(started) }.value
        let decryption = Task.detached {
            AttachmentProtection.decryptInPlace(vault: vault, path: path, session: lockSession)
        }
        try await Task.sleep(for: .milliseconds(200))
        finish.signal()
        let result = await decryption.value

        #expect((try? result.get()) == "attachments/pic.png")
        #expect(try Data(contentsOf: folder.url.appendingPathComponent("attachments/pic.png")) == Data("newer".utf8))
        #expect(!folder.exists(path))
    }
}
