import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Where the notes of the agent go (docs/09, "Nastavení > Agent"): the folder of a saved conversation, per vault.
/// Empty means the default one, `Agent` in the Inbox folder.
struct OutputFolderSection: View {
    let vault: Vault
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var field = ""
    @State private var isInvalid = false
    @FocusState private var focused: Bool

    private var stored: String? { settings.settings(for: vault.id).outputFolder }
    private var defaultFolder: String { VaultSession.defaultAgentOutputFolder(in: vault) }

    var body: some View {
        Section {
            LabeledContent("Save conversations to") {
                HStack(spacing: 8) {
                    TextField("Folder", text: $field, prompt: Text(verbatim: defaultFolder))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .focused($focused)
                        .onSubmit(commit)
                    Button("Use Default") {
                        field = ""
                        commit()
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(stored == nil && field.isEmpty)
                }
            }
            if isInvalid {
                Text("This is not a folder of the vault.").chromeFont(12).foregroundStyle(chrome.dangerText)
            }
        } header: {
            Text("Notes of the Agent")
        } footer: {
            Text(
                """
                A conversation you save from the panel goes to this folder of the vault as a new note. The default is \
                “\(defaultFolder)”. A folder that does not exist is created. A folder excluded below is refused, and in a \
                password-protected folder the note is encrypted.
                """)
        }
        .onAppear { field = stored ?? "" }
        // Leaving the field saves it too, not only Return.
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
        .onChange(of: stored) { _, value in
            if !isInvalid { field = value ?? "" }
        }
        // Another vault: its own folder, and no error of the one before.
        .onChange(of: vault.id) {
            isInvalid = false
            field = stored ?? ""
        }
    }

    private func commit() {
        isInvalid = !settings.setOutputFolder(field, for: vault.id)
        if !isInvalid { field = stored ?? "" }
    }
}
