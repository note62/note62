import LockKit
import SharedUI
import SwiftUI
import SyncKit
import ThemeKit
import UIKit
import UniformTypeIdentifiers

/// Synchronization › Encryption (`docs/06-sync.md`, ADR 0007): turning it on while the account is set up, the password
/// of an encrypted server, a new password and a new recovery key. The behavior is the one of the Mac and lives in
/// `SyncSettingsModel`; these views only show it. The dialogs it opens are in ``EncryptionDialogs``.
struct SyncEncryptionSection: View {
    @Bindable var model: SyncSettingsModel
    let service: SyncService
    @Binding var passwordMode: PasswordSheet.Mode?
    @Binding var confirmsRenewal: Bool
    @Binding var confirmsRemoval: Bool
    let convert: (EncryptionConversion) -> Void
    @Environment(\.scenePhase) private var scenePhase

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
                    ActionButton(title: "Encrypt the Existing Vault…") { convert(.encrypt) }
                        .disabled(service.isConverting || service.isInitialDownloadPending)
                }
            }
            if model.encryptionStep == .needsNewVault { newVaultPrompt }
            if needsPassword { passwordPrompt }
        } header: {
            Text("Encryption")
        } footer: {
            footer
        }
        .task(id: service.isEncrypted) { await model.loadRecoveryKeyState() }
    }

    /// The server holds an encrypted vault and this device cannot open it yet.
    private var needsPassword: Bool {
        model.encryptionStep == .needsPassword || service.failure?.kind == .passwordRequired
    }

    @ViewBuilder private var encrypted: some View {
        Label("The data on the server are encrypted.", icon: .lock)
        if service.account.recoveryKeyPending {
            Label(
                "The recovery key of this vault was not confirmed as saved.",
                icon: .alert
            )
            .foregroundStyle(.orange)
            ActionButton(title: "Decide About the Recovery Key…") { model.askAboutRecoveryKey() }
        }
        ActionButton(title: "Change Password…") { passwordMode = .change }
        ActionButton(title: "New Recovery Key…") { confirmsRenewal = true }
        if model.hasRecoveryKey != false { ActionButton(title: "Forgot the password?") { passwordMode = .recover } }
        if model.hasRecoveryKey == true, service.canRemoveRecoveryKey {
            ActionButton(title: "Remove the Recovery Key…") { confirmsRemoval = true }
        } else if model.hasRecoveryKey == false {
            Text("This vault has no recovery key. A forgotten password cannot be reset.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        ActionButton(title: "Turn Off Encryption…") { convert(.decrypt) }
            .disabled(service.isConverting || service.isInitialDownloadPending)
        SyncKeySharingRow(model: model)
    }

    /// The app ended while a conversion was writing to its new place (as on the Mac).
    @ViewBuilder private func interruptedNotice(_ notice: InterruptedConversion) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(SyncConversionTexts.interruptedByEnd)
                Text(verbatim: notice.address).font(.caption.monospaced()).textSelection(.enabled)
            }
        } icon: {
            AppIconView(.alert).foregroundStyle(.orange)
        }
        ActionButton(title: "Dismiss") { service.dismissInterruptedConversion() }
    }

    @ViewBuilder private var newPasswordFields: some View {
        SecureField("Encryption password", text: $model.encryptionPassword)
        SecureField("Repeat the password", text: $model.encryptionPasswordRepeat)
        Label {
            Text(
                // swiftlint:disable:next line_length
                "If you lose the password and the recovery key, nobody can read the data on the server, not even us. The notes on your devices stay as they are."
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
        ActionButton(title: "Create Encrypted Vault", kind: .primary) { Task { await model.createVault() } }
            .disabled(model.encryptionPassword.isEmpty)
    }

    @ViewBuilder private var passwordPrompt: some View {
        Text(
            "Enter the password of the encrypted vault to synchronize. If the server is empty now, a new vault can be set up instead."
        )
        .foregroundStyle(.secondary)
        SecureField("Password", text: $model.encryptionPassword)
            // iCloud Keychain may deliver the shared key later: looked for when the prompt appears and when the app
            // comes to the foreground.
            .task(id: scenePhase) { if scenePhase == .active { await model.lookForSharedKey() } }
        ActionButton(title: "Unlock", kind: .primary) { Task { await model.submitPassword() } }
            .disabled(model.encryptionPassword.isEmpty)
        ActionButton(title: "Forgot the password?") { passwordMode = .recover }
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
                "Names and contents are encrypted on this device before they are sent, so the server cannot read them. A new vault is set up on an empty server. A vault that is already on a server is converted to a new empty place (Encrypt the Existing Vault…); the old data stay where they are, unchanged. Update Note62 on all your devices first, and set it up from one device only. Use at least 12 characters, for example a sentence of several words."
            )
        }
    }
}

/// The dialogs of the encryption: the password sheets, the confirmation of a new recovery key, the recovery key
/// itself and the question about a key nobody confirmed. They hang on the form, not on a row of it.
struct EncryptionDialogs: ViewModifier {
    let model: SyncSettingsModel
    @Binding var passwordMode: PasswordSheet.Mode?
    @Binding var confirmsRenewal: Bool
    @Binding var confirmsRemoval: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: $passwordMode) { mode in
                PasswordSheet(model: model, mode: mode) {
                    model.dismissSetupError()
                    passwordMode = nil
                }
            }
            .confirmationDialog(
                "Create a new recovery key?", isPresented: $confirmsRenewal, titleVisibility: .visible
            ) {
                Button("Create New Key") { Task { await model.renewRecoveryKey() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The current recovery key stops working.")
            }
            .confirmationDialog(
                "Remove the recovery key without a replacement?", isPresented: $confirmsRemoval,
                titleVisibility: .visible
            ) {
                Button("Remove the Recovery Key", role: .destructive) { Task { await model.removeRecoveryKey() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    // swiftlint:disable:next line_length
                    "Only the password opens the vault from now on, and a forgotten password cannot be reset. The old words stop working, except on a copy of the server made before (a backup)."
                )
            }
            .sheet(isPresented: showsRecoveryKey) { RecoveryKeySheet(model: model) }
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

    private var showsRecoveryKey: Binding<Bool> {
        Binding(
            get: { if case .recoveryKey = model.encryptionStep { true } else { false } },
            set: { _ in })
    }
}

extension View {
    func encryptionDialogs(
        model: SyncSettingsModel, passwordMode: Binding<PasswordSheet.Mode?>, confirmsRenewal: Binding<Bool>,
        confirmsRemoval: Binding<Bool>
    ) -> some View {
        modifier(
            EncryptionDialogs(
                model: model, passwordMode: passwordMode, confirmsRenewal: confirmsRenewal,
                confirmsRemoval: confirmsRemoval))
    }
}

/// Changing the password, or setting a new one with the recovery key.
struct PasswordSheet: View {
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
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    switch mode {
                    case .change:
                        SecureField("Current password", text: $current)
                    case .recover:
                        TextField("Recovery key (24 words)", text: $phrase, axis: .vertical)
                            .lineLimit(3...5)
                            .plainInput()
                    }
                    SecureField("New password", text: $new)
                    SecureField("Repeat the password", text: $repeated)
                }
                if let error = model.setupError { Section { SetupErrorText(error: error) } }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle(mode == .change ? "Change the password" : "Reset the password with the recovery key")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { close() } }
                FlatToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(working || new.isEmpty || (mode == .change ? current.isEmpty : phrase.isEmpty))
                }
            }
        }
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

/// The 24 words, shown once. The sheet does not close before the user confirms they saved them.
struct RecoveryKeySheet: View {
    let model: SyncSettingsModel
    @State private var saved = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Write these 24 words down in this order and keep them safe. They are not shown again.")
                        .fixedSize(horizontal: false, vertical: true)
                    if case .recoveryKey(let key) = model.encryptionStep { RecoveryKeyWords(key: key) }
                    Text("Without the password and this key, the encrypted data on the server are lost.")
                        .font(.callout)
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle("I saved the recovery key in a safe place", isOn: $saved)
                }
                .padding(20)
            }
            .background(palette.background)
            .navigationTitle("Your recovery key")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { Task { await model.confirmRecoveryKeySaved() } }.disabled(!saved)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    /// Only this device can paste it (no Universal Clipboard), and the pasteboard drops it after two minutes.
    static func copy(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
    }
}

/// The 24 words of a recovery key with the ways to keep them: the pasteboard and the share sheet (also "Save to
/// Files"). The cover of the app hides them in the app switcher.
struct RecoveryKeyWords: View {
    let key: RecoveryKey
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RecoveryKeyGrid(key: key)
            ActionButton(title: "Copy") { RecoveryKeySheet.copy(key.phrase) }
            ShareLink(item: key.phrase) { Text("Share…") }
                .buttonStyle(TouchButtonStyle(base: AppButtonStyle(.secondary, palette: palette)))
        }
    }
}

/// The numbered words: two columns, one at the accessibility text sizes, where two would cut them.
struct RecoveryKeyGrid: View {
    let key: RecoveryKey
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), alignment: .leading),
                count: typeSize.isAccessibilitySize ? 1 : 2),
            spacing: 6
        ) {
            ForEach(Array(key.words.enumerated()), id: \.offset) { index, word in
                Text(verbatim: "\(index + 1). \(word)").font(.body.monospaced())
            }
        }
        .padding(10)
        .background(palette.control, in: RoundedRectangle(cornerRadius: 8))
    }
}
