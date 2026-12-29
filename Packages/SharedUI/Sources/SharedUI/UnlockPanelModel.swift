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
    /// A neutral hint, not an error: the biometry has nothing stored yet, or it did not recognize the person.
    public private(set) var hint: String?

    /// The "Forgot the password?" part is open: the user chose the way back with the recovery key.
    public var showsRecovery: Bool

    /// The link that opens the password part.
    public static var passwordLinkTitle: String { String(localized: "Unlock with Password") }

    /// The password, its button and the recovery key are on screen. While the biometry can unlock, only the link
    /// ``passwordLinkTitle`` stands for them (docs/16).
    public var showsPassword: Bool { passwordIsOpen || !canUseBiometrics }
    /// The button of the biometry is on screen.
    public var canUseBiometrics: Bool { locks.canUnlockWithBiometrics }
    /// The person asked for the password, so the cursor goes to its field.
    public private(set) var typesPassword = false
    /// Stays open once it was: nothing disappears under the hands of the person.
    private var passwordIsOpen: Bool
    @ObservationIgnored private let startsWithRecovery: Bool

    @ObservationIgnored private let locks: VaultLockModel
    @ObservationIgnored private weak var session: VaultSession?
    /// What the person wants to read: its journal opens after the unlocking.
    @ObservationIgnored private let path: String?

    public init(locks: VaultLockModel, startsWithRecovery: Bool = false) {
        self.locks = locks
        self.showsRecovery = startsWithRecovery
        self.startsWithRecovery = startsWithRecovery
        passwordIsOpen = startsWithRecovery
        path = nil
    }

    /// The panel in place of the locked content at `path`. A closed journal asks also while the other notes are
    /// unlocked, and only that journal opens.
    public init(session: VaultSession, path: String?, startsWithRecovery: Bool = false) {
        locks = session.locks
        showsRecovery = startsWithRecovery
        self.startsWithRecovery = startsWithRecovery
        passwordIsOpen = startsWithRecovery
        self.session = session
        self.path = path
    }

    private var isLocked: Bool {
        if locks.state == .locked { return true }
        guard let path, let session else { return false }
        return locks.state == .unlocked && session.isInClosedJournal(path)
    }

    /// The biometry may be asked for without a tap, when the screen comes up: the notes are locked, the device can
    /// do it, and the user did not choose the recovery key (an automatic unlock would close that flow).
    public var unlocksWithBiometricsOnShow: Bool {
        !showsRecovery && !busy && isLocked && locks.problem == nil && canUseBiometrics
    }

    /// The screen comes up, for the first time or again: only the biometry and the link, unless the biometry cannot
    /// be used. With `asksAtOnce` it is asked for without a tap (``unlocksWithBiometricsOnShow``).
    public func comeUp(asksAtOnce: Bool) async {
        guard !busy else { return }
        password = ""
        phrase = ""
        newPassword = ""
        error = nil
        hint = nil
        typesPassword = false
        showsRecovery = startsWithRecovery
        passwordIsOpen = startsWithRecovery
        await locks.checkDeviceKey()
        if !canUseBiometrics, !busy {
            passwordIsOpen = true
            // The device could do it, so it says why it is not offered.
            if locks.hasDeviceKey == false, locks.biometricsAvailable, !locks.deviceKeyStoreFailed, isLocked {
                hint = LockText.message(LockModelError.biometricsUnavailable)
            }
        }
        if asksAtOnce, !Task.isCancelled { await unlockWithBiometricsOnShow() }
    }

    /// The person chose the link.
    public func showPassword() {
        passwordIsOpen = true
        typesPassword = true
    }

    /// Asks for the biometry at once when ``unlocksWithBiometricsOnShow``; otherwise does nothing.
    public func unlockWithBiometricsOnShow() async {
        guard unlocksWithBiometricsOnShow else { return }
        await unlockWithBiometrics()
    }

    public var canUnlockWithPassword: Bool { !busy && !password.isEmpty }
    public var canReset: Bool { !busy && !phrase.isEmpty && !newPassword.isEmpty }

    public func unlockWithBiometrics() async {
        await run { try await self.locks.unlockWithBiometrics() }
        // Too many attempts, a changed fingerprint: the password is the only way now.
        if !canUseBiometrics { passwordIsOpen = true }
    }

    public func unlockWithPassword() async {
        guard canUnlockWithPassword else { return }
        passwordIsOpen = true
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
            if let path { session?.openJournal(containing: path) }
            error = nil
            hint = nil
        } catch LockModelError.biometricsCancelled {
            // The person knows.
            error = nil
            hint = nil
        } catch let failure as LockModelError where [.biometricsUnavailable, .biometricsFailed].contains(failure) {
            // Expected before the first unlock with the password, and the password is at hand: information.
            error = nil
            hint = LockText.message(failure)
        } catch {
            hint = nil
            self.error = LockText.message(error)
        }
    }
}
