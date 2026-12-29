import SharedUI
import SwiftUI
import ThemeKit

/// The dialog "New Vault": the name and the optional PARA structure. The vault is a new folder in Documents of the
/// app (#1213). An existing folder can only be opened, never replaced.
struct NewVaultSheet: View {
    let appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var form: NewVaultModel
    /// The attempt that runs; closing the dialog cancels it.
    @State private var work: Task<Void, Never>?
    @FocusState private var nameFocused: Bool

    init(appModel: AppModel) {
        self.appModel = appModel
        _form = State(
            initialValue: NewVaultModel(location: appModel.container?.documents, fileSystem: .coordinated))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let existing = form.existing {
                    existingFolder(existing)
                } else {
                    fields
                }
            }
            .flatForm()
            .navigationTitle(form.existing == nil ? Text("New Vault") : Text("The Folder Already Exists"))
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if form.existing == nil {
                    FlatToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel, action: cancel)
                            .keyboardShortcut(.cancelAction)
                    }
                    FlatToolbarItem(placement: .confirmationAction) {
                        Button("Create", action: create)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!form.canCreate || form.isSubmitting)
                    }
                }
            }
        }
        .environment(\.buttonsOnCard, true)
        // A swipe cancels the attempt only after the sheet is gone, too late for one that just finished.
        .interactiveDismissDisabled(work != nil)
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var fields: some View {
        Section {
            TextField(String(), text: $form.name)
                .accessibilityLabel(Text("Vault Name"))
                .focused($nameFocused)
                .submitLabel(.done)
                .onSubmit(create)
        } header: {
            Text("Vault Name")
        }
        .disabled(form.isSubmitting)
        .onAppear { nameFocused = true }
        Section {
            Toggle("Create PARA structure", isOn: $form.createsPara)
                .disabled(form.isSubmitting)
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("The vault is kept in the app. Deleting Note62 deletes it, unless you set up synchronization.")
                if let message = form.hint ?? form.failure {
                    Label(message, icon: .alert).foregroundStyle(palette.danger)
                }
                if form.isSubmitting {
                    ProgressView("Creating the vault…")
                }
            }
        }
    }

    @ViewBuilder private func existingFolder(_ folder: URL) -> some View {
        Section {
            Text(
                """
                There is already a folder named “\(folder.lastPathComponent)” in this location. \
                You can open it as a vault (nothing in it changes) or choose another name.
                """
            )
        }
        Section {
            Button("Open as Vault", action: openExisting)
                .keyboardShortcut(.defaultAction)
            Button("Choose Another Name") { form.chooseAnotherName() }
                .keyboardShortcut(.cancelAction)
        }
        .disabled(form.isSubmitting)
    }

    /// The attempt is cancelled at once: `onDisappear` comes only after the dismissal.
    private func cancel() {
        work?.cancel()
        dismiss()
    }

    private func create() {
        // Return reaches both the field and the default button: one attempt at a time.
        guard work == nil, form.canCreate else { return }
        work = Task {
            open(await form.submitInBackground())
            work = nil
        }
    }

    private func openExisting() {
        guard work == nil else { return }
        work = Task {
            open(await form.openExistingInBackground())
            work = nil
        }
    }

    private func open(_ request: NewVaultRequest?) {
        guard let request, !Task.isCancelled else { return }
        let appModel = appModel
        let location = form.location
        // Not the task of the dialog: the opening outlives it.
        Task { await appModel.open(newVault: request, in: location) }
        dismiss()
    }
}
