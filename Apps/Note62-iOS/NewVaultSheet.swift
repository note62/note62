import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers

/// The dialog "New Vault", as on the Mac: name, location, optional PARA structure. An existing folder can only be
/// opened, never replaced.
struct NewVaultSheet: View {
    let appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var form = NewVaultModel(fileSystem: .coordinated)
    @State private var locationName: String?
    @State private var isPickingLocation = false
    @State private var pickerFailure: String?
    /// The attempt that runs; closing the dialog cancels it.
    @State private var work: Task<Void, Never>?
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let existing = form.existing {
                    existingFolder(existing)
                } else {
                    fields
                }
            }
            .navigationTitle(form.existing == nil ? Text("New Vault") : Text("The Folder Already Exists"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if form.existing == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel, action: cancel)
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Create", action: create)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!form.canCreate || form.isSubmitting)
                    }
                }
            }
        }
        // The folder comes with security-scoped access; the model holds it while it works in the folder.
        .fileImporter(isPresented: $isPickingLocation, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                choose(url)
            case .failure(let error):
                guard (error as? CocoaError)?.code != .userCancelled else { return }
                pickerFailure = (error as NSError).localizedDescription
            }
        }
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
            if let locationName {
                Label(locationName, icon: .folder)
            } else {
                Text("Choose a location").foregroundStyle(palette.muted)
            }
            Button("Choose…") { isPickingLocation = true }
        } header: {
            Text("Location")
        }
        .disabled(form.isSubmitting)
        Section {
            Toggle("Create PARA structure", isOn: $form.createsPara)
                .disabled(form.isSubmitting)
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if let message = form.hint ?? pickerFailure ?? form.failure {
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

    private func choose(_ url: URL) {
        let access = SecurityScope(url: url)
        defer { withExtendedLifetime(access) {} }
        locationName = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
        pickerFailure = nil
        form.location = url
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
