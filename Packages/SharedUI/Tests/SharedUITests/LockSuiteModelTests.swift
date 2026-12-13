import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The suite of new key pairs (docs/16, hybrid post-quantum wrapping): hybrid where the system can, classical otherwise,
/// and the model says which. The "no X-Wing" cases run on every system through `LockServices.hybridSupported`.
@MainActor
@Suite struct LockSuiteModelTests {
    @Test func withoutHybridSupportANewPairIsClassicalAndTheModelSaysSo() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(hybridSupported: false))
        defer { session.stop() }
        #expect(session.locks.suite == nil)
        #expect(!session.locks.hybridSupported)

        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(session.locks.suite == .classical)
        #expect(session.locks.state == .unlocked)
        let key = try session.locks.publicKey()
        let locked = try LockedFile.encrypt(Data("x".utf8), to: key)
        let suite = try LockedFile.suite(of: locked)
        #expect(suite == .classical)

        session.locks.refresh()
        #expect(session.locks.suite == .classical)
    }

    @Test(.enabled(if: LockKeySuite.hybrid.isSupportedHere))
    func withHybridSupportANewPairIsHybridAndStaysSo() async throws {
        let folder = try lockNotesFolder()
        let first = try await makeLockSession(folder, services: lockServices())
        _ = try await first.locks.setUp(password: "pw", withRecovery: false)
        #expect(first.locks.suite == .hybrid)
        #expect(first.locks.hybridSupported)
        let kid = try first.locks.publicKey().kid
        let keyFile = folder.url.appendingPathComponent(".note62/lock-keys/\(kid).json")
        let before = try Data(contentsOf: keyFile)
        first.stop()

        // A system that cannot do hybrid sees the pair as hybrid and never rewrites it as a classical one.
        let second = try await makeLockSession(folder, services: lockServices(hybridSupported: false))
        defer { second.stop() }
        second.locks.refresh()
        #expect(second.locks.suite == .hybrid)
        #expect(!second.locks.hybridSupported)
        let after = try Data(contentsOf: keyFile)
        #expect(after == before)
    }

    @Test func hybridErrorsHaveTheirOwnModelErrors() {
        #expect(LockModelError.from(LockError.hybridUnsupported) == .hybridUnsupported)
        #expect(LockModelError.from(LockError.downgradeRefused) == .downgradeRefused)
    }
}
