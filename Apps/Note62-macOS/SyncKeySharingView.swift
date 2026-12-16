import SharedUI
import SwiftUI

/// The switch for sharing the vault key between the devices of one Apple Account through iCloud Keychain
/// (`docs/adr/0007-sifrovani-vaultu.md`). Off by default; the text says what changes. The logic is in
/// `SyncSettingsModel`.
struct SyncKeySharingRow: View {
    @Bindable var model: SyncSettingsModel

    var body: some View {
        // A VStack, not a Group: `.task` on a Group runs for its children only, and while the state is still
        // `.unavailable` there are none, so the state would never be read.
        VStack(alignment: .leading, spacing: 6) {
            if model.keySharing != .unavailable {
                Toggle("Share the key between my devices through iCloud Keychain", isOn: isOn)
                    .disabled(model.keySharing != .on && model.keySharing != .off)
                Text(
                    // swiftlint:disable:next line_length
                    "A new device then joins the encrypted server without the password. The security of the vault then also depends on your Apple Account and on the passcodes of all devices signed in to it. Turning this off removes the shared copy of the key; devices that already received it keep it."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                if model.keySharing == .unknown {
                    Text("The state could not be read. Check the connection to the server.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: model.service.account) { await model.refreshKeySharing() }
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { model.keySharing == .on || model.keySharing == .changing(to: true) },
            set: { value in Task { await model.setKeySharing(value) } })
    }
}
