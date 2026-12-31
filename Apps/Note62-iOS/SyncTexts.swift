import SharedUI
import SwiftUI
import SyncKit

/// An error of a run in words; the technical detail (a status code) is below, small. Never holds a password.
struct SyncFailureText: View {
    let failure: SyncFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label {
                Text(message)
            } icon: {
                AppIconView(.alert).foregroundStyle(.stateWarning)
            }
            .fontWeight(.medium)
            if !failure.detail.isEmpty, failure.kind != .suspiciousDeletion, failure.kind != .firstSyncDecision {
                Text(failure.detail)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var message: LocalizedStringKey {
        switch failure.kind {
        case .notConfigured: "The synchronization is not set up completely. Test the connection in the settings."
        case .unauthorized:
            "The server did not accept the credentials. Check the user name and password in the settings."
        case .network: "The server cannot be reached. The next attempt follows by itself."
        case .server: "The server answered with an error. The next attempt follows by itself."
        case .suspiciousDeletion:
            "Many files are missing on one side. That looks like a failure, not a deletion, so nothing was deleted."
        case .firstSyncDecision:
            "This device and the server both hold notes. Nothing is synchronized until you choose how to join them."
        case .passwordRequired:
            "The server holds an encrypted vault and this device needs its password. Enter it in the settings."
        case .serverNotEncrypted:
            "The server no longer holds an encrypted vault. Nothing is uploaded. Check the encryption in the sync settings."
        case .encryption:
            "The encrypted data on the server could not be used. Nothing was deleted. The next attempt follows by itself."
        case .other: "The synchronization failed. The next attempt follows by itself."
        }
    }
}

/// Why the form could not be saved or the switch could not be turned on.
struct SetupErrorText: View {
    let error: SyncSetupError

    var body: some View {
        Label {
            switch error {
            case .notConfigured: Text("The address or the bucket is not valid.")
            case .missingCredentials: Text("Enter the user name and the password.")
            case .notTested: Text("Test the connection first.")
            case .header(let problem): Text(HeaderProblemText.text(problem))
            case .encryption(let problem): EncryptionProblemText(problem: problem)
            case .keychain(let message):
                VStack(alignment: .leading) {
                    Text("The Keychain refused to store the credentials.")
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: {
            AppIconView(.alert).foregroundStyle(.stateWarning)
        }
    }
}

enum HeaderProblemText {
    static func text(_ problem: CustomHeaders.Problem) -> LocalizedStringKey {
        switch problem {
        case .emptyName: "A header needs a name."
        case .invalidName: "A header name may contain only letters, digits and - _ . characters."
        case .forbiddenName: "This header is set by the app itself and cannot be replaced."
        case .duplicateName: "A header name is used twice."
        case .invalidValue: "A header needs a value without line breaks."
        case .tooMany: "There are too many headers."
        }
    }
}

/// What went wrong with the encryption, in words (no password, no key and no file content is ever in it).
struct EncryptionProblemText: View {
    let problem: SyncEncryptionProblem

    var body: some View {
        switch problem {
        case .weakPassword:
            Text("The password is too weak: use at least 12 characters, and not only a few different ones.")
        case .passwordsDiffer: Text("The passwords differ.")
        case .lossNotAcknowledged: Text("Confirm that you understand a lost password cannot be recovered.")
        case .turnOffFirst: Text("Turn the synchronization off before you turn encryption on.")
        case .recoveryKeyNotConfirmed: Text("Decide about the recovery key of this vault first.")
        case .wrongPassword: Text("The password is wrong. Nothing was changed.")
        case .wrongRecoveryKey: Text("The recovery key does not belong to this vault.")
        case .invalidRecoveryKey: Text("The recovery key is not valid. Check all 24 words.")
        case .noRecoveryKey: Text("No recovery key was created for this vault.")
        case .serverNotEmpty:
            Text("Encryption can only be set up on an empty server. This one already holds files.")
        case .serverNotEncrypted: Text("The server does not hold an encrypted vault.")
        case .passwordRequired: Text("Enter the password of the encrypted vault.")
        case .headerChanged: Text("Another device changed the vault at the same time. Try again.")
        case .unreachable(let detail), .other(let detail):
            VStack(alignment: .leading) {
                Text("The encryption could not use what is on the server.")
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
