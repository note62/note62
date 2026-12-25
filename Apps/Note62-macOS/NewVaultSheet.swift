import AppKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The dialog "New Vault": name, location, optional PARA structure. It replaces the system save panel, which asks
/// whether to "replace" a folder that exists; here an existing folder can only be opened, never replaced.
struct NewVaultSheet: View {
    let appModel: AppModel
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss
    @Environment(AppearanceModel.self) private var appearance
    @State private var form = NewVaultModel(location: NewVaultSheet.defaultLocation)
    /// Access to the chosen location (a sandboxed app has it only for a folder picked in the open panel).
    @State private var scope: SecurityScope?
    @FocusState private var nameFocused: Bool

    /// The direct build starts in the Documents folder; the sandboxed one has no access to any folder until one is
    /// chosen.
    private static var defaultLocation: URL? {
        BuildFlavor.isDirect ? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first : nil
    }

    var body: some View {
        Group {
            if let existing = form.existing {
                existingFolder(existing)
            } else {
                formBody
            }
        }
        .padding(20)
        .frame(width: 420)
        .foregroundStyle(chrome.text)
        .tint(chrome.accent)
        .background(chrome.chrome)
    }

    private var formBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Vault").chromeFont(14, .semibold)
            VStack(alignment: .leading, spacing: 4) {
                Text("Vault Name").chromeFont(12).foregroundStyle(chrome.muted)
                TextField("", text: $form.name).modifier(QueryFieldStyle(width: nil))
                    .focused($nameFocused).onSubmit { submit() }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Location").chromeFont(12).foregroundStyle(chrome.muted)
                HStack(spacing: 8) {
                    Text(locationText).chromeFont(12).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Choose…") { chooseLocation() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
            }
            Toggle("Create PARA structure", isOn: $form.createsPara)
                .toggleStyle(.checkbox).chromeFont(12)
            if let message = form.hint ?? form.failure {
                Label(message, icon: .alert).chromeFont(12)
                    .foregroundStyle(chrome.dangerText)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Create") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(!form.canCreate)
            }
        }
        .onAppear { nameFocused = true }
    }

    private func existingFolder(_ folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The Folder Already Exists").chromeFont(14, .semibold)
            Text(
                """
                There is already a folder named “\(folder.lastPathComponent)” in this location. \
                You can open it as a vault (nothing in it changes) or choose another name.
                """
            )
            .chromeFont(12).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Choose Another Name") { form.chooseAnotherName() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Open as Vault") { open(form.openExisting()) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            }
        }
    }

    private var locationText: String {
        form.location.map { ($0.path as NSString).abbreviatingWithTildeInPath }
            ?? String(localized: "Choose a location")
    }

    private func chooseLocation() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose where to create the vault")
        panel.prompt = String(localized: "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = form.location
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scope = SecurityScope(url: url)
        form.location = url
    }

    private func submit() {
        guard form.canCreate else { return }
        open(form.submit())
    }

    /// Opens the folder. A folder inside the chosen location has no access of its own in the sandbox, so a bookmark
    /// is made while the location is still open and the folder is opened through it.
    private func open(_ request: NewVaultRequest?) {
        guard let request else { return }
        let keepAccess = scope
        // Read before the sheet closes: the task below outlives the view.
        let appearance = appearance
        let folder = (try? VaultBookmark(folder: request.folder).resolve().url) ?? request.folder
        dismiss()
        Task {
            await appModel.open(folder: folder, createWelcomeNote: request.isNew)
            // A request superseded meanwhile, or a switch the person declined, leaves another vault in the window,
            // which must not get the folders or the offer.
            let opened = appModel.session?.vault.rootURL.resolvingSymlinksInPath().path
            if let session = appModel.session, opened == folder.resolvingSymlinksInPath().path {
                if request.createsPara { _ = try? session.vault.applyParaTemplate(names: .forApp) }
                // The last, optional step of a new vault (#824): the wizard of the agent instructions.
                if request.isNew {
                    await AgentInstructionsAction.offerForNewVault(session, appearance: appearance)
                }
            }
            withExtendedLifetime(keepAccess) {}
        }
    }
}
