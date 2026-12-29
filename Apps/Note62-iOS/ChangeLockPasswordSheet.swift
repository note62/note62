import SharedUI
import SwiftUI

/// The dialog "Change Password…" of the password protected notes (docs/16). The work is in
/// ``ChangeLockPasswordModel``.
struct ChangeLockPasswordSheet: View {
    let onClose: () -> Void
    @State private var model: ChangeLockPasswordModel
    @Environment(\.themePalette) private var palette

    init(locks: VaultLockModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _model = State(initialValue: ChangeLockPasswordModel(locks: locks))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Current password", text: $model.current)
                    SecureField("New password", text: $model.new)
                    SecureField("Repeat the password", text: $model.repeated)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let error = model.error { Text(verbatim: error).foregroundStyle(.red) }
                        Text(verbatim: ChangeLockPasswordModel.scope)
                        Text(verbatim: ChangeLockPasswordModel.olderCopies)
                    }
                }
                .disabled(model.busy)
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Change the password")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { onClose() }.disabled(model.busy)
                }
                FlatToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { if await model.save() { onClose() } } }.disabled(!model.canSave)
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
    }
}
