import LockKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// The screen of a locked note and the unlock panel shared with the dialog of the ribbon (docs/16).

// MARK: - Locked note screen

/// The middle column for a locked note: the lock, Touch ID, the password and the way back with the recovery key.
struct LockedNoteView: View {
    let session: VaultSession
    let path: String

    var body: some View {
        VStack(spacing: 14) {
            AppIconView(.lock, size: 48.5)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(LockedNoteName.stem(VaultPath.name(of: path))).font(.title2.weight(.semibold))
            Text("This note is locked.").foregroundStyle(.secondary)
            UnlockPanel(session: session, path: path)
        }
        .padding(32)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Touch ID, the password and the way back with the recovery key: the part of the locked note screen and of the
/// dialog of the ribbon that unlocks all locked notes.
struct UnlockPanel: View {
    let session: VaultSession

    /// `path`: the locked content the panel stands for; `nil` unlocks the notes and opens no journal.
    init(session: VaultSession, path: String? = nil, startsWithRecovery: Bool = false) {
        self.session = session
        _model = State(
            initialValue: UnlockPanelModel(
                session: session, path: path, startsWithRecovery: startsWithRecovery))
    }

    @State private var model: UnlockPanelModel
    @Environment(\.chrome) private var chrome

    private var locks: VaultLockModel { session.locks }

    var body: some View {
        VStack(spacing: 14) {
            content
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            if let hint = model.hint {
                Text(hint).font(.callout).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
            }
            if locks.deviceKeyStoreFailed { DeviceKeyNotice() }
        }
        .onAppear { locks.refresh() }
    }

    @ViewBuilder private var content: some View {
        @Bindable var model = model
        if locks.state == .notConfigured {
            Text("This vault has no keys for locked notes on this device. Sync the vault or check again.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Check Again") { locks.refresh() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        } else if locks.problem != nil {
            Text("The keys of this vault cannot be read.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Check Again") { locks.refresh() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        } else {
            if locks.biometricsAvailable && !locks.deviceKeyStoreFailed {
                Button {
                    Task { await model.unlockWithBiometrics() }
                } label: {
                    Label("Unlock with Touch ID", icon: .touchID).padding(.horizontal, 8)
                }
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(model.busy)
                .padding(.vertical, 8)
            }
            SecureField("Password", text: $model.password)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.unlockWithPassword() } }
                .disabled(model.busy)
            Button("Unlock") { Task { await model.unlockWithPassword() } }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(!model.canUnlockWithPassword)
            recoverySection
        }
    }

    @ViewBuilder private var recoverySection: some View {
        @Bindable var model = model
        DisclosureGroup("Forgot the password?", isExpanded: $model.showsRecovery) {
            if locks.hasRecoveryKey {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Recovery key (24 words)", text: $model.phrase, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                        .autocorrectionDisabled()
                    SecureField("New password", text: $model.newPassword).textFieldStyle(.roundedBorder)
                    Button("Reset Password and Unlock") { Task { await model.resetPassword() } }
                        .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                        .disabled(!model.canReset)
                }
                .padding(.top, 6)
            } else {
                Text("No recovery key was created for this vault. Without the password the notes cannot be opened.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            }
        }
        .padding(.top, 8)
    }
}
