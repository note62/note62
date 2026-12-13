import AgentKit
import Foundation
import SharedUI

/// A store that holds one read or one removal until the test lets it go, to force an interleaving.
actor GatedStore: SecretStore {
    private var values: [String: String] = [:]
    private var gateRead = false
    private var gateRemoval = false
    private var gateWrite = false
    private var blocked: CheckedContinuation<Void, Never>?
    private var announce: CheckedContinuation<Void, Never>?
    private var isBlocked = false

    func gateNextRead() { gateRead = true }
    func gateNextRemoval() { gateRemoval = true }
    func gateNextWrite() { gateWrite = true }

    func waitUntilBlocked() async {
        if isBlocked { return }
        await withCheckedContinuation { announce = $0 }
    }

    func release() {
        blocked?.resume()
        blocked = nil
        isBlocked = false
    }

    private func hold() async {
        isBlocked = true
        announce?.resume()
        announce = nil
        await withCheckedContinuation { blocked = $0 }
    }

    func secret(for account: String) async -> String? {
        let value = values[account]
        if gateRead {
            gateRead = false
            await hold()
        }
        return value
    }

    func setSecret(_ value: String, for account: String) async throws {
        values[account] = value
        if gateWrite {
            gateWrite = false
            await hold()
        }
    }

    func removeSecret(for account: String) async throws {
        if gateRemoval {
            gateRemoval = false
            await hold()
        }
        values[account] = nil
    }
}

/// A store whose removal can be made to fail, as the Keychain may.
actor FailingRemovalStore: SecretStore {
    private var values: [String: String] = [:]
    private var failing = false
    struct Refused: Error {}

    func failRemoval() { failing = true }
    func secret(for account: String) -> String? { values[account] }
    func setSecret(_ value: String, for account: String) { values[account] = value }
    func removeSecret(for account: String) throws {
        if failing { throw Refused() }
        values[account] = nil
    }
}
