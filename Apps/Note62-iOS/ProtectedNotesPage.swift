import SharedUI
import SwiftUI

/// The settings of the password protected notes of the vault (docs/16): locking and unlocking all of them at once, the
/// time of inactivity after which they lock again, the key protection and the recovery key.
struct ProtectedNotesPage: View {
    let session: VaultSession
    @AppStorage(LockServices.idleMinutesKey) private var idleMinutes = 5
    @State private var flow: LockFlow?
    @State private var changesPassword = false
    @Environment(\.themePalette) private var palette

    private var locks: VaultLockModel { session.locks }

    private static let choices: [(value: Int, title: LocalizedStringKey)] = [
        (1, "1 Minute"), (5, "5 Minutes"), (15, "15 Minutes"), (30, "30 Minutes"), (0, "Never"),
    ]

    var body: some View {
        CardForm {
            stateSection
            Section {
                Picker("Lock After Inactivity", selection: $idleMinutes) {
                    ForEach(Self.choices, id: \.value) { Text($0.title).tag($0.value) }
                }
            } footer: {
                Text("After this time without activity the key leaves the memory and protected notes are hidden.")
            }
            if locks.state != .notConfigured {
                Section("Password") {
                    ActionButton(title: "Change Password…") { changesPassword = true }
                        .disabled(locks.problem != nil)
                }
            }
            keyProtectionSection
            recoverySection
        }
        .settingsPage("Password Protection")
        .sheet(item: $flow) { item in
            LockFlowSheet(session: session, flow: item) { flow = nil }.onDialogPalette()
        }
        .sheet(isPresented: $changesPassword) {
            ChangeLockPasswordSheet(locks: locks) { changesPassword = false }.onDialogPalette()
        }
        .onAppear { locks.refresh() }
    }

    @ViewBuilder private var stateSection: some View {
        Section {
            switch locks.state {
            case .notConfigured:
                Text("Protect a note with a password first. The settings of the protection appear here then.")
                    .foregroundStyle(palette.muted)
            case .locked:
                Label("The protected notes are locked.", icon: .lock)
                ActionButton(title: "Unlock Notes…", kind: .primary) { flow = .unlockAll }
            case .unlocked:
                Label("The protected notes are unlocked.", icon: .unlock)
                ActionButton(title: "Lock Notes") { session.lockNotes() }
            }
        }
    }

    @ViewBuilder private var keyProtectionSection: some View {
        switch locks.suite {
        case .hybrid:
            Section {
                Text("The key protection of this vault is post-quantum (X-Wing).")
            } header: {
                Text("Key Protection")
            }
        case .classical:
            Section {
                if locks.hybridSupported {
                    Text(
                        """
                        This vault uses classic key protection (X25519), which a future quantum computer could break. \
                        Switching to post-quantum protection is not available yet.
                        """
                    )
                    .foregroundStyle(palette.muted)
                } else {
                    Text(
                        """
                        This vault uses classic key protection (X25519), which a future quantum computer could break, \
                        because this system has no post-quantum protection (iOS 26 or newer).
                        """
                    )
                    .foregroundStyle(palette.muted)
                }
            } header: {
                Text("Key Protection")
            }
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private var recoverySection: some View {
        Section {
            if locks.hasRecoveryKey {
                Text("This vault has a recovery key.")
            } else {
                Text("No recovery key was created. Without the password the protected notes cannot be opened.")
                    .foregroundStyle(palette.muted)
            }
            ActionButton(title: "Create Recovery Key…") { flow = .recoveryKey }
                .disabled(locks.state != .unlocked)
                // The two buttons are one group.
                .listRowSeparator(.hidden, edges: .bottom)
            ActionButton(title: "Reset Password with Recovery Key…") { flow = .resetPassword }
                .disabled(!locks.hasRecoveryKey)
        } header: {
            Text("Recovery Key")
        } footer: {
            if locks.state != .unlocked {
                Text("Unlock the notes first to create a recovery key.")
            }
        }
    }
}
