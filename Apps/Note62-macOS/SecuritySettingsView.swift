import SharedUI
import SwiftUI
import ThemeKit

/// Settings of the password protected notes of the vault of the window the user was in last (docs/16): when the notes lock again after
/// inactivity, and the recovery key.
struct SecuritySettingsView: View {
    @Environment(ActiveSync.self) private var active

    var body: some View {
        if let session = active.session {
            if session.locks.state == .notConfigured {
                message("Protect a note with a password first. The settings of the protection appear here then.")
            } else {
                SecurityForm(session: session).id(session.vault.id)
            }
        } else {
            message("Open a vault to set up the protection of its notes.")
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        SettingsForm {
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxHeight: .infinity)
    }
}

private struct SecurityForm: View {
    let session: VaultSession
    @AppStorage(LockServices.idleMinutesKey) private var idleMinutes = 5
    @State private var flow: LockFlow?
    @State private var changesPassword = false
    @Environment(\.chrome) private var chrome

    private var locks: VaultLockModel { session.locks }

    private static let choices: [(value: Int, title: LocalizedStringKey)] = [
        (1, "1 Minute"), (5, "5 Minutes"), (15, "15 Minutes"), (30, "30 Minutes"), (0, "Never"),
    ]

    var body: some View {
        SettingsForm {
            Section {
                LabeledContent("Lock After Inactivity") {
                    AppPopup(
                        options: Self.choices.map { (value: $0.value, title: Text($0.title)) },
                        selection: $idleMinutes)
                }
            } footer: {
                Text("After this time without activity the key leaves the memory and protected notes are hidden.")
            }
            Section("Password") {
                Button("Change Password…") { changesPassword = true }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(locks.problem != nil)
            }
            Section {
                switch locks.suite {
                case .hybrid:
                    Text("The key protection of this vault is post-quantum (X-Wing).")
                case .classical:
                    if locks.hybridSupported {
                        Text(
                            """
                            This vault uses classic key protection (X25519), which a future quantum computer could break. \
                            Switching to post-quantum protection is not available yet.
                            """
                        )
                        .foregroundStyle(.secondary)
                    } else {
                        Text(
                            """
                            This vault uses classic key protection (X25519), which a future quantum computer could break, \
                            because this system has no post-quantum protection (macOS 26 or newer).
                            """
                        )
                        .foregroundStyle(.secondary)
                    }
                case nil:
                    EmptyView()
                }
            } header: {
                Text("Key Protection")
            }
            Section {
                if locks.hasRecoveryKey {
                    Text("This vault has a recovery key.")
                } else {
                    Text("No recovery key was created. Without the password the protected notes cannot be opened.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Create Recovery Key…") { flow = .recoveryKey }
                        .disabled(locks.state != .unlocked)
                    Button("Reset Password with Recovery Key…") { flow = .resetPassword }
                        .disabled(!locks.hasRecoveryKey)
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            } header: {
                Text("Recovery Key")
            } footer: {
                if locks.state != .unlocked {
                    Text("Unlock the notes first to create a recovery key.")
                }
            }
        }
        .frame(maxHeight: .infinity)
        .sheet(item: $flow) { item in
            LockFlowSheet(session: session, flow: item) { flow = nil }
        }
        .sheet(isPresented: $changesPassword) {
            ChangeLockPasswordSheet(locks: locks) { changesPassword = false }
        }
    }
}
