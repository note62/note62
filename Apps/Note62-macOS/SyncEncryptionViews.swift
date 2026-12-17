import AppKit
import LockKit
import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// Settings › Synchronization › Encryption (`docs/06-sync.md`, ADR 0007): turning it on while the account is set up,
/// the password of an encrypted server, a new password and a new recovery key. The logic is in
/// `SyncSettingsModel`; these views only show it.
struct SyncEncryptionSection: View {
    @Bindable var model: SyncSettingsModel
    let service: SyncService
    @State private var sheet: PasswordSheet.Mode?
    @State private var confirmsRenewal = false
    @State private var confirmsRemoval = false
    /// Kept here, not made in the sheet's content: the parent is drawn again whenever the service changes, and a model
    /// made then would lose the recovery key, the progress and the final notes.
    @State private var conversionModel: SyncConversionModel?
    @Environment(\.chrome) private var chrome

    var body: some View {
        Section {
            if let notice = service.interruptedConversion { interruptedNotice(notice) }
            if service.isEncrypted {
                encrypted
            } else {
                Toggle("Encrypt the data on the server", isOn: $model.encryptServer)
                    .disabled(service.isEnabled)
                if service.isEnabled {
                    Text("To encrypt a new setup, turn the synchronization off first and use an empty server.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if model.encryptServer && !service.isEnabled { newPasswordFields }
                if service.isEnabled {
                    Button("Encrypt the Existing Vault…") {
                        conversionModel = SyncConversionModel(service: service, direction: .encrypt)
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(service.isConverting)
                }
            }
            if model.encryptionStep == .needsNewVault { newVaultPrompt }
            if service.failure?.kind == .serverNotEncrypted { serverNotEncryptedNotice }
            if needsPassword { passwordPrompt }
        } header: {
            Text("Encryption")
        } footer: {
            footer
        }
        .sheet(isPresented: Binding(get: { conversionModel != nil }, set: { if !$0 { conversionModel = nil } })) {
            if let conversionModel {
                SyncConversionSheet(model: conversionModel) {
                    self.conversionModel = nil
                    Task { await model.load() }
                }
            }
        }
        .sheet(item: $sheet) { mode in
            PasswordSheet(model: model, mode: mode) {
                model.dismissSetupError()
                sheet = nil
            }
        }
        .confirmationDialog("Create a new recovery key?", isPresented: $confirmsRenewal) {
            Button("Create New Key") { Task { await model.renewRecoveryKey() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current recovery key stops working.")
        }
        .confirmationDialog(
            "Remove the recovery key without a replacement?", isPresented: $confirmsRemoval, titleVisibility: .visible
        ) {
            Button("Remove the Recovery Key", role: .destructive) { Task { await model.removeRecoveryKey() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                // swiftlint:disable:next line_length
                "Only the password opens the vault from now on, and a forgotten password cannot be reset. The old words stop working, except on a copy of the server made before (a backup)."
            )
        }
        .task(id: service.isEncrypted) { await model.loadRecoveryKeyState() }
        .sheet(isPresented: showsRecoveryKey) {
            RecoveryKeySheet(model: model)
        }
        .alert("Do you have the recovery key of this vault?", isPresented: asksAboutKey) {
            Button("I Have a Saved Key") { Task { await model.keepRecoveryKey() } }
            Button("Create a New Key") { Task { await model.replaceUnconfirmedRecoveryKey() } }
        } message: {
            Text(
                // swiftlint:disable:next line_length
                "It is not known whether the recovery key of this vault was saved. A new key replaces the old one, which then stops working."
            )
        }
    }

    private var asksAboutKey: Binding<Bool> {
        Binding(
            get: { model.encryptionStep == .recoveryKeyUnconfirmed },
            set: { if !$0 { model.dismissRecoveryKeyQuestion() } })
    }

    /// The server holds an encrypted vault and this Mac cannot open it yet.
    private var needsPassword: Bool {
        model.encryptionStep == .needsPassword || service.failure?.kind == .passwordRequired
    }

    private var showsRecoveryKey: Binding<Bool> {
        Binding(
            get: { if case .recoveryKey = model.encryptionStep { true } else { false } },
            set: { _ in })
    }

    /// The app ended while a conversion was writing to its new place: the account was not switched, but something may be
    /// left at the new place, and it is not known what (it is not removed without knowing).
    @ViewBuilder private func interruptedNotice(_ notice: InterruptedConversion) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    // swiftlint:disable:next line_length
                    "A conversion to a new place was interrupted when the app ended. This Mac still uses the old place, which was not changed. Something may be left at the new place: delete it there before you try again."
                )
                Text(verbatim: notice.address).font(.caption.monospaced()).textSelection(.enabled)
                Button("Dismiss") { service.dismissInterruptedConversion() }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        } icon: {
            AppIconView(.alert).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var encrypted: some View {
        Label("The data on the server are encrypted.", icon: .lock)
        if service.account.recoveryKeyPending {
            Label(
                "The recovery key of this vault was not confirmed as saved.",
                icon: .alert
            )
            .foregroundStyle(.orange)
            Button("Decide About the Recovery Key…") { model.askAboutRecoveryKey() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
        HStack {
            Button("Change Password…") { sheet = .change }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Button("New Recovery Key…") { confirmsRenewal = true }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Button("Forgot the password?") { sheet = .recover }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(model.hasRecoveryKey == false)
        }
        if model.hasRecoveryKey == true, service.canRemoveRecoveryKey {
            Button("Remove the Recovery Key…") { confirmsRemoval = true }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        } else if model.hasRecoveryKey == false {
            Text("This vault has no recovery key. A forgotten password cannot be reset.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        Button("Turn Off Encryption…") {
            conversionModel = SyncConversionModel(service: service, direction: .decrypt)
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        .disabled(service.isConverting)
        SyncKeySharingRow(model: model)
    }

    @ViewBuilder private var newPasswordFields: some View {
        SecureField("Encryption password", text: $model.encryptionPassword)
        SecureField("Repeat the password", text: $model.encryptionPasswordRepeat)
        Label {
            Text(
                // swiftlint:disable:next line_length
                "If you lose the password and the recovery key, nobody can read the data on the server, not even us. The notes on your Macs stay as they are."
            )
        } icon: {
            AppIconView(.alert).foregroundStyle(.orange)
        }
        Toggle("I understand that a lost password cannot be recovered", isOn: $model.understandsPasswordLoss)
    }

    /// The account is encrypted but the server holds no vault: a new one with a new password.
    @ViewBuilder private var newVaultPrompt: some View {
        Text("There is no encrypted vault on this server. Set up a new one with a new password.")
            .foregroundStyle(.secondary)
        newPasswordFields
        Button("Create Encrypted Vault") { Task { await model.createVault() } }
            .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            .disabled(model.encryptionPassword.isEmpty)
    }

    /// The server presented an encrypted vault before and does not any more. Nothing is uploaded readable: the user
    /// decides, and the only way on without encryption is to set the account up again.
    @ViewBuilder private var serverNotEncryptedNotice: some View {
        Label {
            Text(
                // swiftlint:disable:next line_length
                "The server no longer holds an encrypted vault, for example because its owner turned the encryption off. Nothing is uploaded from this Mac. To go on without encryption, remove the credentials and set the synchronization up again; the notes on this Mac stay."
            )
        } icon: {
            AppIconView(.alert).foregroundStyle(.orange)
        }
    }

    /// An account without encryption whose server now requires it (its owner turned the encrypted transport on).
    private var serverNowRequiresEncryption: Bool {
        !service.isEncrypted && service.isEnabled && service.failure?.kind == .passwordRequired
    }

    @ViewBuilder private var passwordPrompt: some View {
        if serverNowRequiresEncryption {
            Label {
                Text(
                    // swiftlint:disable:next line_length
                    "The server now requires encryption. Enter the password of its vault to go on. The connection and the credentials stay, and only what changed is transferred."
                )
            } icon: {
                AppIconView(.lock)
            }
        } else {
            Text(
                "Enter the password of the encrypted vault to synchronize. If the server is empty now, a new vault can be set up instead."
            )
            .foregroundStyle(.secondary)
        }
        SecureField("Password", text: $model.encryptionPassword)
        HStack {
            Button("Unlock") {
                Task {
                    if service.isEnabled || model.encryptionStep != .needsPassword {
                        await model.unlock()
                    } else {
                        await model.setEnabled(true)
                    }
                }
            }
            .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            .disabled(model.encryptionPassword.isEmpty)
            Button("Forgot the password?") { sheet = .recover }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
    }

    @ViewBuilder private var footer: some View {
        if service.isEncrypted {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    // swiftlint:disable:next line_length
                    "Changing the password does not revoke the old one: whoever knows it, or holds an old recovery key, can still open the data on the server. If the password leaks, set up a new vault on a new server."
                )
                Text(
                    // swiftlint:disable:next line_length
                    "Encryption is turned off by converting the vault to a new empty place. The old encrypted data stay where they are, unchanged."
                )
            }
        } else {
            Text(
                // swiftlint:disable:next line_length
                "Names and contents are encrypted on this Mac before they are sent, so the server cannot read them. A new vault is set up on an empty server. A vault that is already on a server is converted to a new empty place (Encrypt the Existing Vault…); the old data stay where they are, unchanged. Update Note62 on all your devices first, and set it up from one device only. Use at least 12 characters, for example a sentence of several words."
            )
        }
    }
}

/// Changing the password, or setting a new one with the recovery key.
private struct PasswordSheet: View {
    enum Mode: String, Identifiable {
        case change
        case recover
        var id: String { rawValue }
    }

    let model: SyncSettingsModel
    let mode: Mode
    let close: () -> Void
    @State private var current = ""
    @State private var phrase = ""
    @State private var new = ""
    @State private var repeated = ""
    @State private var working = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(mode == .change ? "Change the password" : "Reset the password with the recovery key").font(.headline)
            switch mode {
            case .change:
                SecureField("Current password", text: $current)
            case .recover:
                TextField("Recovery key (24 words)", text: $phrase, axis: .vertical).lineLimit(3...5)
            }
            SecureField("New password", text: $new)
            SecureField("Repeat the password", text: $repeated)
            if let error = model.setupError { SetupErrorText(error: error) }
            HStack {
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Spacer()
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(working || new.isEmpty || (mode == .change ? current.isEmpty : phrase.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { model.dismissSetupError() }
    }

    private func save() async {
        working = true
        defer { working = false }
        let done =
            switch mode {
            case .change: await model.changePassword(current: current, new: new, repeated: repeated)
            case .recover: await model.recover(phrase: phrase, newPassword: new, repeated: repeated)
            }
        if done { close() }
    }
}

/// The 24 words, shown once. The dialog does not close before the user confirms they saved them.
private struct RecoveryKeySheet: View {
    let model: SyncSettingsModel
    @State private var saved = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your recovery key").font(.headline)
            Text("Write these 24 words down in this order and keep them safe. They are not shown again.")
                .fixedSize(horizontal: false, vertical: true)
            if case .recoveryKey(let key) = model.encryptionStep { RecoveryKeyWordsView(key: key) }
            Text("Without the password and this key, the encrypted data on the server are lost.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("I saved the recovery key in a safe place", isOn: $saved)
            HStack {
                Spacer()
                Button("Continue") { Task { await model.confirmRecoveryKeySaved() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(!saved)
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }
}

/// The 24 words of a recovery key with a button that copies them (the clipboard is emptied after two minutes).
struct RecoveryKeyWordsView: View {
    let key: RecoveryKey
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 6
            ) {
                ForEach(Array(key.words.enumerated()), id: \.offset) { index, word in
                    Text(verbatim: "\(index + 1). \(word)").font(.body.monospaced()).textSelection(.enabled)
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Button("Copy") { Self.copy(key.phrase) }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
    }

    /// The pasteboard is emptied after two minutes (when nothing else was copied meanwhile).
    private static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // Marked as concealed, so that clipboard managers do not keep it.
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        pasteboard.declareTypes([.string, concealed], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setString("", forType: concealed)
        let count = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            if NSPasteboard.general.changeCount == count { NSPasteboard.general.clearContents() }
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
        case .serverNotEncrypted: Text("The server does not hold an encrypted vault. Nothing was uploaded.")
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
