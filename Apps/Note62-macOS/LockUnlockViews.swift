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
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(LockedNoteName.stem(VaultPath.name(of: path))).font(.title2.weight(.semibold))
            Text("This note is locked.").foregroundStyle(.secondary)
            UnlockPanel(session: session)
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

    init(session: VaultSession, startsWithRecovery: Bool = false) {
        self.session = session
        _showsRecovery = State(initialValue: startsWithRecovery)
    }

    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    /// A neutral hint (not an error): Touch ID has nothing stored yet.
    @State private var hint: String?
    @State private var showsRecovery = false
    @State private var phrase = ""
    @State private var newPassword = ""
    @Environment(\.chrome) private var chrome

    private var locks: VaultLockModel { session.locks }

    var body: some View {
        VStack(spacing: 14) {
            content
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            if let hint {
                Text(hint).font(.callout).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
            }
            if locks.deviceKeyStoreFailed { DeviceKeyNotice() }
        }
        .onAppear { locks.refresh() }
    }

    @ViewBuilder private var content: some View {
        if locks.state == .notConfigured {
            Text("This vault has no keys for locked notes on this device. Sync the vault or check again.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Check Again") { locks.refresh() }
        } else if locks.problem != nil {
            Text("The keys of this vault cannot be read.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Check Again") { locks.refresh() }
        } else {
            if locks.biometricsAvailable && !locks.deviceKeyStoreFailed {
                Button {
                    Task { await unlock { try await locks.unlockWithBiometrics() } }
                } label: {
                    Label("Unlock with Touch ID", systemImage: "touchid").frame(maxWidth: .infinity)
                }
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(busy)
            }
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit { unlockWithPassword() }
                .disabled(busy)
            Button("Unlock") { unlockWithPassword() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(busy || password.isEmpty)
            recoverySection
        }
    }

    @ViewBuilder private var recoverySection: some View {
        DisclosureGroup("Forgot the password?", isExpanded: $showsRecovery) {
            if locks.hasRecoveryKey {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Recovery key (24 words)", text: $phrase, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                        .autocorrectionDisabled()
                    SecureField("New password", text: $newPassword).textFieldStyle(.roundedBorder)
                    Button("Reset Password and Unlock") {
                        let words = phrase
                        let fresh = newPassword
                        Task {
                            await unlock { try await locks.resetPassword(recoveryPhrase: words, newPassword: fresh) }
                            phrase = ""
                            newPassword = ""
                        }
                    }
                    .disabled(busy || phrase.isEmpty || newPassword.isEmpty)
                }
                .padding(.top, 6)
            } else {
                Text("No recovery key was created for this vault. Without the password the notes cannot be opened.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            }
        }
        .padding(.top, 8)
    }

    private func unlockWithPassword() {
        guard !password.isEmpty, !busy else { return }
        let entered = password
        Task {
            await unlock { try await locks.unlock(password: entered) }
            password = ""
        }
    }

    private func unlock(_ action: () async throws -> Void) async {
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
