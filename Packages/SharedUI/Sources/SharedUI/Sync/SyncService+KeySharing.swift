import Foundation
import SyncKit

/// Sharing of the vault key between the devices of one Apple Account through iCloud Keychain (`SharedVaultKeyStore`,
/// ADR 0007). Off by default. The copy of this device never goes away by this: turning the sharing on adds the shared
/// copy, turning it off removes it (and so removes it from the other devices' iCloud Keychain; a device that already
/// copied the key keeps working).
extension SyncService {
    var sharingStore: (any SharedVaultKeyStore)? { keys as? any SharedVaultKeyStore }

    /// The sharing can be offered: the account is encrypted and the key store can share.
    public var canShareKey: Bool { account.isEncrypted && sharingStore != nil }

    /// Whether the key of the vault is shared now. Needs the server (the header holds the ID the shared copy is kept
    /// under), so an unreachable server is an error.
    public func isKeyShared() async throws -> Bool {
        guard canShareKey, let store = sharingStore else { return false }
        let vaultID = try await headerVaultID()
        do { return try await store.loadSharedKey(vaultID: vaultID) != nil } catch { throw Self.keychain(error) }
    }

    /// Turns the sharing on or off. On: the key of this device is checked against the header (a stale key is never
    /// shared) and stored as the shared copy; refused while the recovery key of the vault is unconfirmed, because the
    /// other devices would then join without anybody having decided about it. Off: the shared copy is removed, after
    /// this device is made sure to hold the key itself.
    public func setKeyShared(_ shared: Bool) async throws {
        guard let store = sharingStore else {
            throw SyncSetupError.encryption(.other(String(localized: "The key store cannot share keys.")))
        }
        try await exclusive {
            guard account.isEncrypted else { throw SyncSetupError.encryption(.serverNotEncrypted) }
            if shared {
                guard !account.recoveryKeyPending else { throw SyncSetupError.encryption(.recoveryKeyNotConfirmed) }
                guard let key = try await loadDeviceKey() else { throw SyncSetupError.encryption(.passwordRequired) }
                try await requireMatchesServer(key)
                let vaultID = try await headerVaultID()
                do { try await store.saveSharedKey(key, vaultID: vaultID) } catch { throw Self.keychain(error) }
            } else {
                let vaultID = try await headerVaultID()
                try await keepKeyOnThisDevice(from: store, vaultID: vaultID)
                do { try await store.removeSharedKey(vaultID: vaultID) } catch { throw Self.keychain(error) }
            }
        }
    }

    /// A key that iCloud Keychain brought for the encrypted vault on the server, checked against the header
    /// (`keyCheck`) and kept on this device; the account becomes an encrypted one. `false` when there is no such key,
    /// or it is not the key of this vault (the password is needed then). A Keychain that cannot be read is no reason
    /// to stop: the password still works.
    func adoptSharedKey() async throws -> Bool {
        guard let store = sharingStore else { return false }
        return try await exclusive {
            let vaultID: String
            do { vaultID = try await headerVaultID() } catch SyncSetupError.encryption(.serverNotEncrypted) {
                return false
            }
            guard let key = try? await store.loadSharedKey(vaultID: vaultID) else { return false }
            do { try await requireMatchesServer(key) } catch SyncSetupError.encryption(.passwordRequired) {
                return false
            }
            await quiesce()
            defer { resume() }
            try await adopt(key, holdingSync: account.recoveryKeyPending)
            return true
        }
    }

    /// Looks again for the shared key when a run failed for the lack of one: iCloud Keychain may deliver it later.
    /// With a key the synchronization goes on; `false` when the password is still needed.
    @discardableResult
    public func lookForSharedKey() async -> Bool {
        guard failure?.kind == .passwordRequired, (try? await hasUsableKey()) == true else { return false }
        await syncNow()
        return true
    }

    // MARK: Internals

    /// The ID in the header of the vault on the server.
    private func headerVaultID() async throws -> String {
        try await mapped {
            switch try await VaultEncryption.inspect(try await rawAdapter()) {
            case .encrypted(let header, _): return header.vaultID
            case .plain: throw VaultEncryptionError.remoteNotEncrypted
            }
        }
    }

    private func loadDeviceKey() async throws -> VaultKey? {
        do { return try await keys.loadKey(account: keyAccount) } catch { throw Self.keychain(error) }
    }

    /// The key opens the vault on the server (the header's `keyCheck`), else `passwordRequired`.
    private func requireMatchesServer(_ key: VaultKey) async throws {
        _ = try await mapped {
            try await VaultEncryption.unlock(try await rawAdapter(), key: key, configuration: encryption)
        }
    }

    /// Before the shared copy goes: a key that opens the vault on the server is on this device, so that turning the
    /// sharing off never leaves a device without it. A key of this device that no longer fits (the server holds
    /// another vault now) is replaced by the shared one when that fits.
    private func keepKeyOnThisDevice(from store: any SharedVaultKeyStore, vaultID: String) async throws {
        if let own = try await loadDeviceKey(), try await matchesServer(own) { return }
        let shared: VaultKey?
        do { shared = try await store.loadSharedKey(vaultID: vaultID) } catch { throw Self.keychain(error) }
        guard let shared, try await matchesServer(shared) else { return }
        do { try await keys.saveKey(shared, account: keyAccount) } catch { throw Self.keychain(error) }
    }

    private func matchesServer(_ key: VaultKey) async throws -> Bool {
        do {
            try await requireMatchesServer(key)
            return true
        } catch SyncSetupError.encryption(.passwordRequired) {
            return false
        }
    }
}
