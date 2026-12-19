import LockKit
import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// Settings › Synchronization › Encryption › "Encrypt the Existing Vault…" and "Turn Off Encryption…"
/// (`docs/06-sync.md`, ADR 0007, issue #631): the vault is converted to a new, empty place, and the account is switched
/// to it only after it was checked. The logic is in `SyncConversionModel` and `SyncService`; these views show it.
struct SyncConversionSheet: View {
    let model: SyncConversionModel
    let close: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.step {
            case .form: form
            case .recoveryKey(let key): recoveryKey(key)
            case .running: running
            case .done(let result): done(result)
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled(model.step != .form)
        .onDisappear {
            model.cancel()
            model.finish()
        }
    }

    private var title: LocalizedStringKey {
        model.direction == .encrypt ? "Encrypt the Existing Vault" : "Turn Off Encryption"
    }

    // swiftlint:disable line_length
    private var intro: LocalizedStringKey {
        model.direction == .encrypt
            ? "The vault of this Mac is uploaded encrypted to a new, empty place and checked. Only then does this Mac switch to it. The old place is never changed or deleted."
            : "The vault of this Mac is uploaded readable to a new, empty place and checked. Only then does this Mac switch to it and forget the key. The old place is never changed or deleted."
    }

    private var hint: LocalizedStringKey {
        model.direction == .encrypt
            ? "Before you start, update Note62 on all your devices and let them synchronize. Afterwards switch the other devices to the new address and the password."
            : "The data will be readable by whoever can read the new place. Afterwards switch the other devices to the new address."
    }
    // swiftlint:enable line_length

    private var passwordHeader: LocalizedStringKey {
        model.direction == .encrypt ? "Encryption password" : "Password of the encrypted vault"
    }

    private var acknowledgement: LocalizedStringKey {
        model.direction == .encrypt
            ? "I understand that a lost password cannot be recovered"
            : "I understand that the data become readable on the new place"
    }

    private var submitTitle: LocalizedStringKey {
        model.direction == .encrypt ? "Continue" : "Turn Off Encryption"
    }

    // MARK: Form

    @ViewBuilder private var form: some View {
        Text(title).font(.headline)
        if let blocker = model.blocker {
            Label {
                SyncConversionBlockerText(blocker: blocker)
            } icon: {
                AppIconView(.alert).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Close") { close() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            }
        } else {
            formBody
        }
    }

    @ViewBuilder private var formBody: some View {
        @Bindable var model = model
        Text(intro).fixedSize(horizontal: false, vertical: true)
        Form {
            Section("The new place (it must be empty)") {
                LabeledContent("Server Type") {
                    AppSegmentedControl(
                        options: [(SyncAdapterKind.webDAV, Text("WebDAV")), (SyncAdapterKind.s3, Text("S3"))],
                        selection: $model.kind)
                }
                switch model.kind {
                case .webDAV:
                    TextField("Address", text: $model.webDAVURL, prompt: Text(verbatim: ""))
                    TextField("User", text: $model.user, prompt: Text("Same as the old place (same server only)"))
                    SecureField("Password", text: $model.password, prompt: Text("Same as the old place"))
                case .s3:
                    TextField("Endpoint", text: $model.s3Endpoint, prompt: Text(verbatim: ""))
                    TextField("Region", text: $model.s3Region, prompt: Text(verbatim: ""))
                    TextField("Bucket", text: $model.s3Bucket)
                    TextField("Folder in the Bucket", text: $model.s3Prefix, prompt: Text(verbatim: ""))
                    TextField("Access Key ID", text: $model.accessKeyID, prompt: Text("Same as the old place"))
                    SecureField("Secret Access Key", text: $model.secretKey, prompt: Text("Same as the old place"))
                }
            }
            Section(passwordHeader) {
                SecureField("Password", text: $model.vaultPassword)
                if model.direction == .encrypt {
                    SecureField("Repeat the password", text: $model.vaultPasswordRepeat)
                }
                Toggle(acknowledgement, isOn: $model.acknowledged)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        Text(hint)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Text("The new place must be another folder, bucket or vault, not another address of the old one.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        errors
        HStack {
            Button("Cancel", role: .cancel) {
                // Also while the preparation runs: a conversion that was closed must not go on.
                model.cancel()
                close()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Spacer()
            Button(submitTitle) { Task { await model.submit() } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(!model.canSubmit || !model.acknowledged)
        }
    }

    @ViewBuilder private var errors: some View {
        if let error = model.setupError { SetupErrorText(error: error) }
        if let problem = model.problem {
            SyncConversionProblemText(problem: problem)
            if model.leftovers > 0 {
                Label {
                    Text(
                        "\(model.leftovers) objects could not be removed from the new place. Delete them there yourself."
                    )
                } icon: {
                    AppIconView(.alert).foregroundStyle(.orange)
                }
            }
        }
    }

    // MARK: Recovery key

    @ViewBuilder private func recoveryKey(_ key: RecoveryKey) -> some View {
        SyncConversionRecoveryKey(model: model, key: key)
    }

    // MARK: Running

    @ViewBuilder private var running: some View {
        Text(title).font(.headline)
        if let progress = model.service.conversion {
            if progress.phase == .uploading, progress.total > 0 {
                ProgressView(value: Double(progress.handled), total: Double(progress.total))
                Text("Uploading \(progress.handled) of \(progress.total) files…")
            } else {
                ProgressView().controlSize(.small)
                Text(phaseText(progress.phase))
            }
        } else {
            ProgressView().controlSize(.small)
        }
        Text("The old place is not changed. If anything fails or you cancel, this Mac stays on it.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Cancel Conversion") { model.cancel() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(model.service.conversion?.phase == .switching)
        }
    }

    private func phaseText(_ phase: SyncConversionProgress.Phase) -> LocalizedStringKey {
        switch phase {
        case .checking: "Bringing the synchronization up to date and checking the new place…"
        case .uploading: "Uploading…"
        case .verifying: "Checking the new place against this Mac…"
        case .switching: "Switching to the new place…"
        }
    }

    // MARK: Done

    private func doneTitle(_ result: ConversionResult) -> LocalizedStringKey {
        result.direction == .encrypt
            ? "The vault is encrypted on the new place." : "The vault is readable on the new place."
    }

    // swiftlint:disable line_length
    private func oldPlaceNote(_ result: ConversionResult) -> LocalizedStringKey {
        result.direction == .encrypt
            ? "The old place still holds the readable data, unchanged. Delete them yourself when you no longer need them."
            : "The old place still holds the encrypted data, unchanged. Delete them yourself when you no longer need them."
    }

    private func otherDevicesNote(_ result: ConversionResult) -> LocalizedStringKey {
        result.direction == .encrypt
            ? "Switch your other devices to the new address and the password. Until then they must not synchronize with the old place: their changes would not reach the new one."
            : "Switch your other devices to the new address. Until then they must not synchronize with the old place: their changes would not reach the new one."
    }
    // swiftlint:enable line_length

    @ViewBuilder private func done(_ result: ConversionResult) -> some View {
        Label(doneTitle(result), icon: .checkCircle)
            .font(.headline)
            .foregroundStyle(.green)
        Text("\(result.fileCount) files were uploaded and checked. This Mac now synchronizes with the new place.")
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(oldPlaceNote(result))
            } icon: {
                AppIconView(.alert).foregroundStyle(.orange)
            }
            Label {
                Text(otherDevicesNote(result))
            } icon: {
                AppIconView(.alert).foregroundStyle(.orange)
            }
            if !result.notTransferred.isEmpty {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            // swiftlint:disable:next line_length
                            "\(result.notTransferred.count) files over the size limit were left out. They are only at the old place: do not delete the old data before you have saved them."
                        )
                        ForEach(result.notTransferred.prefix(5), id: \.path) { file in
                            Text(verbatim: file.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                } icon: {
                    AppIconView(.alert).foregroundStyle(.orange)
                }
            }
            if result.direction == .decrypt {
                if result.keyRemovalFailed {
                    Label {
                        Text(
                            "The key of the old vault could not be removed from the Keychain. The new place does not use it."
                        )
                    } icon: {
                        AppIconView(.alert).foregroundStyle(.orange)
                    }
                } else {
                    Text("The key of the old vault was removed from this Mac.").foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Done") { close() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
        }
    }
}

/// The recovery key of the new vault, shown before anything is written to the new place.
private struct SyncConversionRecoveryKey: View {
    let model: SyncConversionModel
    let key: RecoveryKey
    @State private var saved = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text("Your recovery key").font(.headline)
        Text(
            "Write these 24 words down in this order and keep them safe. They are not shown again. Nothing has been uploaded yet."
        )
        .fixedSize(horizontal: false, vertical: true)
        RecoveryKeyWordsView(key: key)
        Text("Without the password and this key, the encrypted data on the server are lost.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Toggle("I saved the recovery key in a safe place", isOn: $saved)
        if let error = model.setupError { SetupErrorText(error: error) }
        HStack {
            Button("Back") { model.cancel() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Spacer()
            Button("Encrypt and Upload") { Task { await model.confirmRecoveryKeySaved() } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(!saved || model.isWorking)
        }
    }
}

/// Why the synchronization is not ready for a conversion.
struct SyncConversionBlockerText: View {
    let blocker: SyncConversionBlocker

    var body: some View {
        switch blocker {
        case .syncOff:
            Text(
                "The synchronization is off. Turn it on and let it finish first: the vault on this Mac must be a complete copy."
            )
        case .notSynchronized:
            Text("The synchronization has not finished yet. Wait until it ends without an error, then try again.")
        case .failure:
            Text("The last synchronization failed. Fix that first: the vault on this Mac must be a complete copy.")
        case .failedFiles:
            Text("Some files could not be synchronized. Fix that first: the vault on this Mac must be a complete copy.")
        case .deferred:
            Text(
                // swiftlint:disable:next line_length
                "Some files are changing on the server or wait for a lock, so this Mac may hold an older version of them. Wait a moment and try again."
            )
        case .lockMetadata:
            Text(
                // swiftlint:disable:next line_length
                "The keys and state of the locked notes could not be synchronized. Fix that first, or locked notes could be left without their key."
            )
        case .conflicts:
            Text("There are conflicts that wait for you. Resolve them first.")
        case .incomplete:
            Text(
                "Some notes are not synchronized (names that differ only in letter case, or names the server cannot use). Fix that first."
            )
        }
    }
}

/// What went wrong with the conversion, in words: always with what it means for the data (nothing was changed).
struct SyncConversionProblemText: View {
    let problem: SyncConversionProblem

    var body: some View {
        switch problem {
        case .connection(let failure):
            SyncFailureText(failure: failure)
        case .namesTooLong(let paths):
            VStack(alignment: .leading, spacing: 3) {
                label("These names are too long to be stored encrypted. Rename them and try again.")
                pathList(paths)
            }
        case .transferFailed(let paths):
            VStack(alignment: .leading, spacing: 3) {
                label("These files could not be uploaded. Nothing was changed.")
                pathList(paths)
            }
        default:
            label(message)
        }
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            AppIconView(.alert).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private func pathList(_ paths: [String]) -> some View {
        ForEach(paths.prefix(5), id: \.self) { path in
            Text(verbatim: path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if paths.count > 5 { Text("and \(paths.count - 5) more").font(.caption).foregroundStyle(.secondary) }
    }

    private var message: LocalizedStringKey {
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
            "Some files change on the server or wait for a lock and could not be uploaded now. Try again in a moment. Nothing was changed."
        case .accountChanged:
            "The synchronization settings changed while the conversion was prepared. Nothing was changed."
        case .connection, .namesTooLong, .transferFailed: ""
        }
    }
}
