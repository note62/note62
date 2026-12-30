import Foundation
import SyncKit

extension SyncService {
    /// Whether the vault on the server has a recovery key (the header says so; the words are not on the server).
    public func hasRecoveryKey() async throws -> Bool {
        try await exclusive {
            guard account.isEncrypted else { throw SyncSetupError.encryption(.serverNotEncrypted) }
            return try await mapped {
                guard case .encrypted(let header, _) = try await VaultEncryption.inspect(try await rawAdapter())
                else { throw SyncSetupError.encryption(.serverNotEncrypted) }
                return header.recoveryWrap != nil
            }
        }
    }

    /// Whether the recovery key can be taken away here. Not on a `note62d` server: its owner manages the header there
    /// (`note62d encryption`), and a server that holds the key refuses a header without the recovery wrap, so that
    /// nobody who only has the access token can strip it (ADR 0008).
    public var canRemoveRecoveryKey: Bool { account.isEncrypted && account.webDAVProfile?.note62d == nil }

    /// Takes the recovery key away without a new one: the vault is then opened by the password only, and a forgotten
    /// password is final. The key of this device is the proof of access, so it works without the password. Only the
    /// header on the server changes; the data and the other devices are untouched. A copy of the old header (a
    /// backup, a server that keeps versions) still opens with the old words. Nothing is left to confirm after it, so
    /// a key that was never confirmed stops being a question.
    public func removeRecoveryKey() async throws {
        try await exclusive {
            guard account.isEncrypted else { throw SyncSetupError.encryption(.serverNotEncrypted) }
            guard canRemoveRecoveryKey else {
                throw SyncSetupError.encryption(
                    .other(String(localized: "The owner of this server manages the recovery key.")))
            }
            let key: VaultKey?
            do { key = try await keys.loadKey(account: keyAccount) } catch { throw Self.keychain(error) }
            guard let key else { throw SyncSetupError.encryption(.passwordRequired) }
            try await mapped {
                try await VaultEncryption.removeRecoveryKey(on: try await rawAdapter(), key: key)
            }
            try setRecoveryKeyPending(false)
        }
    }
}
