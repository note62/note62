import Foundation
import LockKit

/// Texts of lock failures, the same on both platforms. They never contain a password or a key. The strings are looked
/// up in the string catalog of the app, so each app words them for its own biometry (Touch ID, Face ID).
public enum LockText {
    public static func message(_ error: any Error) -> String {
        switch error {
        case let error as LockModelError: message(error)
        case let error as NoteLockFailure: message(error)
        default: String(localized: "Something went wrong.")
        }
    }

    /// The vault uses the post-quantum key protection (X-Wing) of macOS 26 and newer.
    public static var hybridUnsupported: String {
        String(
            localized: """
                This vault uses a newer key protection that this system cannot use. Open it on macOS or iOS 26 or newer. \
                Nothing was changed.
                """)
    }

    // One text for every case, no decisions.
    // swiftlint:disable:next cyclomatic_complexity
    private static func message(_ error: LockModelError) -> String {
        switch error {
        case .notConfigured: String(localized: "This vault has no keys for locked notes yet.")
        case .alreadyConfigured:
            String(localized: "Locked notes were set up in this vault in the meantime. Unlock with that password.")
        case .orphanKeys:
            String(localized: "The vault has key files but no index of them. Nothing was created over them.")
        case .emptyPassword: String(localized: "Enter a password.")
        case .wrongPassword: String(localized: "The password is wrong.")
        case .wrongRecoveryKey, .invalidRecoveryKey:
            String(localized: "The recovery key is not valid. Check all 24 words.")
        case .noRecoveryKey: String(localized: "No recovery key was created for this vault.")
        case .notUnlocked: String(localized: "Unlock the notes first.")
        case .interrupted: String(localized: "The notes were locked while they were being unlocked. Try again.")
        case .biometricsUnavailable:
            String(localized: "Touch ID is not available for this vault yet. Unlock with the password once.")
        case .biometricsFailed: String(localized: "Unlocking failed. Try again, or use the password.")
        case .biometricsCancelled: String(localized: "Unlocking was cancelled.")
        case .hybridUnsupported: LockText.hybridUnsupported
        case .downgradeRefused:
            String(localized: "The action would move a key to a weaker protection, so it was refused.")
        case .changedElsewhere:
            String(
                localized: """
                    The password protection was changed on another device or in another window meanwhile. Nothing was \
                    changed here. Enter the password that is valid now.
                    """)
        case .failed: String(localized: "The keys could not be used.")
        }
    }

    private static func message(_ error: NoteLockFailure) -> String {
        switch error {
        case .notConfigured: String(localized: "This vault has no keys for locked notes yet.")
        case .notUnlocked: String(localized: "Unlock the notes first.")
        case .notAvailable(let path): String(localized: "“\(path)” cannot be locked or unlocked.")
        case .destinationExists(let path): String(localized: "“\(path)” already exists. Nothing was replaced.")
        case .sourceChanged(let path):
            String(
                localized: """
                    The note changed while it was processed. Both files were kept; “\(path)” holds the earlier text.
                    """)
        case .conflict: String(localized: "Settle the conflict with the file on disk first.")
        case .unreadable(let path): String(localized: "“\(path)” cannot be read.")
        case .hybridUnsupported: LockText.hybridUnsupported
        case .cancelled: String(localized: "Protection was cancelled. Nothing was changed.")
        case .vaultNotFullyRead:
            String(
                localized: """
                    Part of the vault cannot be read, so it is not certain which notes use the attachments. Nothing was \
                    changed. Make the folders readable and try again.
                    """)
        case .failed: String(localized: "The note could not be processed.")
        }
    }
}
