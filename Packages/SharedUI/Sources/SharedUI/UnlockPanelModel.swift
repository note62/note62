import Foundation
import Observation

/// The state and actions of the panel that unlocks the locked notes (docs/16): the biometry, the password and the
/// way back with the recovery key. Both apps show it; they only draw the fields.
///
/// Passwords and recovery phrases live here only until the action ends, then they are cleared.
@MainActor
@Observable
public final class UnlockPanelModel {
    public var password = ""
    public var phrase = ""
    public var newPassword = ""
    public private(set) var busy = false
    /// What went wrong (never contains a password or a key).
    public private(set) var error: String?
    /// A neutral hint, not an error: the biometry has nothing stored yet.
    public private(set) var hint: String?

    @ObservationIgnored private let locks: VaultLockModel

    public init(locks: VaultLockModel) {
        self.locks = locks
    }

    public var canUnlockWithPassword: Bool { !busy && !password.isEmpty }
    public var canReset: Bool { !busy && !phrase.isEmpty && !newPassword.isEmpty }

    public func unlockWithBiometrics() async {
        await run { try await self.locks.unlockWithBiometrics() }
    }

    public func unlockWithPassword() async {
        guard canUnlockWithPassword else { return }
        let entered = password
        await run { try await self.locks.unlock(password: entered) }
        password = ""
    }

    public func resetPassword() async {
        guard canReset else { return }
        let words = phrase
        let fresh = newPassword
        await run { try await self.locks.resetPassword(recoveryPhrase: words, newPassword: fresh) }
        phrase = ""
        newPassword = ""
    }

    private func run(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await action()
            error = nil
            hint = nil
        } catch LockModelError.biometricsUnavailable {
            // Expected before the first unlock with the password: information, not a failure.
            error = nil
            hint = LockText.message(LockModelError.biometricsUnavailable)
        } catch {
            hint = nil
            self.error = LockText.message(error)
        }
    }
}
