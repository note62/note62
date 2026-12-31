import AgentKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The conversations of the agent (docs/09, "Nastavení > Agent"), per vault: how long they are kept (docs/08; older
/// ones are deleted when the panel reads the history), and the folder a saved conversation goes to. An empty folder
/// means the default one, `Agent` in the Inbox folder.
struct ConversationsSection: View {
    let vault: Vault
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var field = ""
    @State private var isInvalid = false
    @FocusState private var focused: Bool

    private var days: Int { settings.settings(for: vault.id).historyRetentionDays }
    private var stored: String? { settings.settings(for: vault.id).outputFolder }
    private var defaultFolder: String { VaultSession.defaultAgentOutputFolder(in: vault) }

    var body: some View {
        Section {
            LabeledContent("Keep conversations") {
                AppPopup(
                    options: AgentSettings.retentionChoices.map { (value: $0, title: Text(label($0))) },
                    selection: Binding(get: { days }, set: { settings.setHistoryRetention(days: $0, for: vault.id) })
                )
                .accessibilityLabel(Text("Keep conversations"))
            }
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
                    .fixedSize()
                    .disabled(stored == nil && field.isEmpty)
                }
            }
            if isInvalid {
                Text("This is not a folder of the vault.").chromeFont(12).foregroundStyle(chrome.dangerText)
            }
        } header: {
            Text("Conversations")
        } footer: {
            Text(
                """
                Conversations are saved on this Mac only, outside the vault: they are not synchronized and not part of a \
                copy of the vault. A conversation that held a note you protect with a password later is encrypted and \
                shows as a locked conversation.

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

    private func label(_ days: Int) -> String {
        switch days {
        case 0: String(localized: "Forever")
        case 7: String(localized: "7 days")
        case 30: String(localized: "30 days")
        case 90: String(localized: "90 days")
        case 365: String(localized: "1 year")
        default: String(localized: "\(days) days")
        }
    }
}
