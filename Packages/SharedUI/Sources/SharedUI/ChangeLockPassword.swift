import Foundation
import LockKit
import Observation

extension VaultLockModel {
    /// Changes the password of the protected notes: only the private key in the key file is wrapped again, so nothing
    /// is encrypted anew and the recovery key, the key stored for Touch ID and the retired pairs keep working
    /// (docs/16). Notes that are locked stay locked, unlocked ones stay unlocked.
    ///
    /// `opened` is the key file the person started from: when the current password does not fit and the file is another
    /// one now, the password was changed elsewhere and ``LockModelError/changedElsewhere`` says so.
    func changePassword(from current: String, to new: String, opened: LockKeyFile? = nil) async throws {
        guard !current.isEmpty, !new.isEmpty else { throw LockModelError.emptyPassword }
        let (file, _) = try loadForUnlock()
        let storage = storage
        let kdf = services.kdf
        let policy = services.policy
        do {
            try await OffMain.job {
                let changed = try file.changingPassword(from: current, to: new, kdf: kdf, policy: policy)
                try storage.replace(file, with: changed)
            }.value
        } catch LockError.wrongPassword where opened != nil && opened != file {
            throw LockModelError.changedElsewhere
        } catch {
            throw LockModelError.from(error)
        }
    }
}

/// The state and the work of the dialog "Change Password…" of the protected notes (docs/16). The apps only draw it.
@MainActor
@Observable
public final class ChangeLockPasswordModel {
    public var current = ""
    public var new = ""
    public var repeated = ""
    public private(set) var busy = false
    public private(set) var error: String?

    @ObservationIgnored private let locks: VaultLockModel
    /// The key file as the dialog last saw it.
    @ObservationIgnored private var opened: LockKeyFile?

    public init(locks: VaultLockModel) {
        self.locks = locks
        opened = try? locks.primaryFile().file
    }

    public var canSave: Bool { !busy && !current.isEmpty && !new.isEmpty && !repeated.isEmpty }

    /// What the new password is for.
    public static var scope: String {
        String(
            localized: """
                The new password applies to all protected notes and journals of this vault. The recovery key and \
                unlocking with Touch ID or Face ID keep working.
                """)
    }

    /// What the change cannot do.
    public static var olderCopies: String {
        String(
            localized: """
                A copy of the vault made before the change (a backup, the history of a server) still opens with the \
                old password.
                """)
    }

    /// Returns `true` when the password was changed and the dialog can close.
    public func save() async -> Bool {
        guard canSave else { return false }
        error = nil
        guard new == repeated else {
            error = String(localized: "The passwords differ.")
            return false
        }
        busy = true
        defer { busy = false }
        do {
            try await locks.changePassword(from: current, to: new, opened: opened)
            current = ""
            new = ""
            repeated = ""
            return true
        } catch {
            self.error = LockText.message(error)
            if error as? LockModelError == .changedElsewhere {
                // The person was told; from now on a wrong password is just wrong.
                current = ""
                opened = try? locks.primaryFile().file
                locks.refresh()
            }
            return false
        }
    }
}
