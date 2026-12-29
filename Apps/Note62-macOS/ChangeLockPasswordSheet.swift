import SharedUI
import SwiftUI
import ThemeKit

/// The dialog "Change Password…" of the password protected notes (docs/16). The work is in
/// ``ChangeLockPasswordModel``.
struct ChangeLockPasswordSheet: View {
    let onClose: () -> Void
    @State private var model: ChangeLockPasswordModel
    @Environment(\.chrome) private var chrome

    init(locks: VaultLockModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _model = State(initialValue: ChangeLockPasswordModel(locks: locks))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Change the password").font(.headline)
            Text(verbatim: ChangeLockPasswordModel.scope).fixedSize(horizontal: false, vertical: true)
            SecureField("Current password", text: $model.current)
            SecureField("New password", text: $model.new)
            SecureField("Repeat the password", text: $model.repeated)
            Text(verbatim: ChangeLockPasswordModel.olderCopies)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = model.error {
                Text(verbatim: error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onClose() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(model.busy)
                Button("Save") { Task { if await model.save() { onClose() } } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(!model.canSave)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 440)
        .interactiveDismissDisabled(model.busy)
    }
}
