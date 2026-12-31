import SwiftUI

// swiftlint:disable line_length

/// The words of the conversion to a new place (`docs/06-sync.md`, ADR 0007), the same on the Mac and on iPhone and
/// iPad; where the Mac says "this Mac", the others say "this device". The catalogs of the apps translate them.
public enum SyncConversionTexts {
    public static func title(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt ? "Encrypt the Existing Vault" : "Turn Off Encryption"
    }

    public static func intro(_ direction: EncryptionConversion) -> LocalizedStringKey {
        #if os(macOS)
        direction == .encrypt
            ? "The vault of this Mac is uploaded encrypted to a new, empty place and checked. Only then does this Mac switch to it. The old place is never changed or deleted."
            : "The vault of this Mac is uploaded readable to a new, empty place and checked. Only then does this Mac switch to it and forget the key. The old place is never changed or deleted."
        #else
        direction == .encrypt
            ? "The vault of this device is uploaded encrypted to a new, empty place and checked. Only then does this device switch to it. The old place is never changed or deleted."
            : "The vault of this device is uploaded readable to a new, empty place and checked. Only then does this device switch to it and forget the key. The old place is never changed or deleted."
        #endif
    }

    public static func hint(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt
            ? "Before you start, update Note62 on all your devices and let them synchronize. Afterwards switch the other devices to the new address and the password."
            : "The data will be readable by whoever can read the new place. Afterwards switch the other devices to the new address."
    }

    public static var otherPlaceNote: LocalizedStringKey {
        "The new place must be another folder, bucket or vault, not another address of the old one."
    }

    public static var newPlaceHeader: LocalizedStringKey { "The new place (it must be empty)" }

    public static func passwordHeader(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt ? "Encryption password" : "Password of the encrypted vault"
    }

    public static func acknowledgement(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt
            ? "I understand that a lost password cannot be recovered"
            : "I understand that the data become readable on the new place"
    }

    public static func submit(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt ? "Continue" : "Turn Off Encryption"
    }

    // MARK: Recovery key

    public static var recoveryKeyIntro: LocalizedStringKey {
        "Write these 24 words down in this order and keep them safe. They are not shown again. Nothing has been uploaded yet."
    }

    public static var recoveryKeyWarning: LocalizedStringKey {
        "Without the password and this key, the encrypted data on the server are lost."
    }

    public static var recoveryKeySaved: LocalizedStringKey { "I saved the recovery key in a safe place" }

    // MARK: Running

    public static func uploading(_ handled: Int, of total: Int) -> LocalizedStringKey {
        "Uploading \(handled) of \(total) files…"
    }

    public static func phase(_ phase: SyncConversionProgress.Phase) -> LocalizedStringKey {
        switch phase {
        case .checking: "Bringing the synchronization up to date and checking the new place…"
        case .uploading: "Uploading…"
        case .verifying:
            #if os(macOS)
            "Checking the new place against this Mac…"
            #else
            "Checking the new place against this device…"
            #endif
        case .switching: "Switching to the new place…"
        }
    }

    public static var runningNote: LocalizedStringKey {
        #if os(macOS)
        "The old place is not changed. If anything fails or you cancel, this Mac stays on it."
        #else
        "The old place is not changed. If anything fails or you cancel, this device stays on it."
        #endif
    }

    // MARK: Done

    public static func doneTitle(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt
            ? "The vault is encrypted on the new place." : "The vault is readable on the new place."
    }

    public static func uploaded(_ count: Int) -> LocalizedStringKey {
        #if os(macOS)
        "\(count) files were uploaded and checked. This Mac now synchronizes with the new place."
        #else
        "\(count) files were uploaded and checked. This device now synchronizes with the new place."
        #endif
    }

    public static func oldPlaceNote(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt
            ? "The old place still holds the readable data, unchanged. Delete them yourself when you no longer need them."
            : "The old place still holds the encrypted data, unchanged. Delete them yourself when you no longer need them."
    }

    public static func otherDevicesNote(_ direction: EncryptionConversion) -> LocalizedStringKey {
        direction == .encrypt
            ? "Switch your other devices to the new address and the password. Until then they must not synchronize with the old place: their changes would not reach the new one."
            : "Switch your other devices to the new address. Until then they must not synchronize with the old place: their changes would not reach the new one."
    }

    public static func leftOut(_ count: Int) -> LocalizedStringKey {
        "\(count) files over the size limit were left out. They are only at the old place: do not delete the old data before you have saved them."
    }

    public static var keyRemovalFailed: LocalizedStringKey {
        "The key of the old vault could not be removed from the Keychain. The new place does not use it."
    }

    public static var keyRemoved: LocalizedStringKey {
        #if os(macOS)
        "The key of the old vault was removed from this Mac."
        #else
        "The key of the old vault was removed from this device."
        #endif
    }

    // MARK: Problems

    public static func blocker(_ blocker: SyncConversionBlocker) -> LocalizedStringKey {
        switch blocker {
        case .syncOff:
            #if os(macOS)
            "The synchronization is off. Turn it on and let it finish first: the vault on this Mac must be a complete copy."
            #else
            "The synchronization is off. Turn it on and let it finish first: the vault on this device must be a complete copy."
            #endif
        case .notSynchronized:
            "The synchronization has not finished yet. Wait until it ends without an error, then try again."
        case .failure:
            #if os(macOS)
            "The last synchronization failed. Fix that first: the vault on this Mac must be a complete copy."
            #else
            "The last synchronization failed. Fix that first: the vault on this device must be a complete copy."
            #endif
        case .failedFiles:
            #if os(macOS)
            "Some files could not be synchronized. Fix that first: the vault on this Mac must be a complete copy."
            #else
            "Some files could not be synchronized. Fix that first: the vault on this device must be a complete copy."
            #endif
        case .deferred:
            #if os(macOS)
            "Some files are changing on the server or are waiting for protection, so this Mac may hold an older version of them. Wait a moment and try again."
            #else
            "Some files are changing on the server or are waiting for protection, so this device may hold an older version of them. Wait a moment and try again."
            #endif
        case .lockMetadata:
            "The keys and state of the locked notes could not be synchronized. Fix that first, or locked notes could be left without their key."
        case .conflicts:
            "There are conflicts that wait for you. Resolve them first."
        case .incomplete:
            "Some notes are not synchronized (names that differ only in letter case, or names the server cannot use). Fix that first."
        }
    }

    public static var namesTooLong: LocalizedStringKey {
        "These names are too long to be stored encrypted. Rename them and try again."
    }

    public static var transferFailed: LocalizedStringKey { "These files could not be uploaded. Nothing was changed." }

    public static func more(_ count: Int) -> LocalizedStringKey { "and \(count) more" }

    /// The sentence of a problem that has one; a failed connection is told by the failure itself, and the problems
    /// with a list of files have ``namesTooLong`` and ``transferFailed``.
    public static func problem(_ problem: SyncConversionProblem) -> LocalizedStringKey {
        switch problem {
        case .notReady: "The synchronization is not ready for a conversion."
        case .wrongDirection: "The vault is already in that state."
        case .samePlace: "The new place must be another folder, not the old one and not inside or around it."
        case .targetNotEmpty:
            "The new place is not empty. A vault is only converted to an empty place. Nothing was written there."
        case .verificationFailed: "The new place does not hold what was uploaded. Nothing was changed."
        case .targetChanged: "Somebody changed the new place during the conversion. Nothing was changed."
        case .disclosureNotAcknowledged: "Confirm that you understand the data become readable on the new place."
        case .alreadyRunning: "A conversion is already running."
        case .credentialsRequired:
            "The new place is on another server. Enter its user name and password: the stored credentials are not sent there."
        case .cancelled: "The conversion was cancelled. Nothing was changed."
        case .notSettled:
            "Some files are changing on the server or are waiting for protection and could not be uploaded now. Try again in a moment. Nothing was changed."
        case .accountChanged:
            "The synchronization settings changed while the conversion was prepared. Nothing was changed."
        case .connection, .namesTooLong, .transferFailed: ""
        }
    }

    public static func leftovers(_ count: Int) -> LocalizedStringKey {
        "\(count) objects could not be removed from the new place. Delete them there yourself."
    }

    /// Shown once at the next start when the app ended while a conversion was writing to its new place.
    public static var interruptedByEnd: LocalizedStringKey {
        #if os(macOS)
        "A conversion to a new place was interrupted when the app ended. This Mac still uses the old place, which was not changed. Something may be left at the new place: delete it there before you try again."
        #else
        "A conversion to a new place was interrupted when the app ended. This device still uses the old place, which was not changed. Something may be left at the new place: delete it there before you try again."
        #endif
    }
}

// swiftlint:enable line_length
