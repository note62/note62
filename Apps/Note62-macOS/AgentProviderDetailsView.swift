import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The key, the model and the address of the provider that is chosen.
struct ProviderDetails: View {
    let kind: ProviderKind
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var keyField = ""
    @State private var modelField = ""
    @State private var addressField = ""
    @FocusState private var addressFocused: Bool
    @State private var addressInvalid = false
    @State private var saving = false
    @State private var loaded = false
    /// What the address field showed when it was loaded and whether the vault had settings of its own then.
    @State private var loadedAddress = ""
    @State private var loadedOwnSettings = false

    var body: some View {
        Group {
            LabeledContent("API Key") {
                HStack(spacing: 8) {
                    SecureField("API Key", text: $keyField, prompt: Text(verbatim: Self.prompt(kind)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit(saveKey)
                    Button("Save Key", action: saveKey)
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(keyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                    if settings.keyState(for: kind) == .stored {
                        Button("Remove Key") { Task { await settings.removeKey(for: kind) } }
                            .buttonStyle(AppButtonStyle(.text, palette: chrome))
                    }
                }
            }
            if case .unavailable(let detail) = settings.keyState(for: kind) {
                Text("The key cannot be stored: \(detail)").chromeFont(11.5).foregroundStyle(chrome.danger)
            }
            // The loading hangs on this one row, which is always there; on the group it would run for every row,
            // also for the ones that appear later (an error line), and wipe what was typed.
            LabeledContent("Model") {
                TextField("Model", text: $modelField, prompt: Text(verbatim: kind.defaultModel))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .onSubmit(saveModel)
                    .onChange(of: modelField) { saveModel() }
            }
            .onAppear { if !loaded { load() } }
            .onChange(of: vaultID) { load() }
            if kind == .ollama { addressRow }
        }
    }

    /// Writes what was typed. It is written as it is typed (and not when the view goes away), so a text loaded from
    /// one scope is never written to another.
    private func saveModel() {
        let typed = modelField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed != settings.model(for: kind, vault: vaultID) else { return }
        settings.setModel(typed, for: kind, vault: vaultID)
    }

    /// The address of Ollama: only a loopback address is accepted (Ollama runs on this Mac).
    private var addressRow: some View {
        Group {
            LabeledContent("Address") {
                TextField(
                    "Address", text: $addressField,
                    prompt: Text(verbatim: ProviderKind.ollama.defaultBaseURL.absoluteString)
                )
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .focused($addressFocused)
                .onSubmit(saveAddress)
                // Leaving the field (another field, another provider, closing Settings) saves it as Return does.
                .onChange(of: addressFocused) { if !addressFocused { saveAddress() } }
                .onDisappear(perform: saveAddress)
                .onChange(of: addressField) { addressInvalid = false }
            }
            if addressInvalid {
                Text("Only an address on this Mac is accepted (localhost or 127.0.0.1).")
                    .chromeFont(11.5).foregroundStyle(chrome.danger)
            }
        }
    }

    private func load() {
        modelField = settings.model(for: kind, vault: vaultID)
        let url = settings.ollamaURL(vault: vaultID)
        addressField = url == ProviderKind.ollama.defaultBaseURL ? "" : url.absoluteString
        addressInvalid = false
        loadedAddress = addressField
        loadedOwnSettings = vaultID.map { settings.usesOwnSettings($0) } ?? false
        loaded = true
    }

    /// Writes the address when it was edited, and only into the scope it was loaded for: when Default / Custom was
    /// switched, the field goes away and must not write into the other scope.
    private func saveAddress() {
        guard
            let written = settings.commitOllamaURL(
                addressField, loadedText: loadedAddress, loadedOwnSettings: loadedOwnSettings, vault: vaultID)
        else { return }
        addressInvalid = !written
        if written { loadedAddress = addressField }
    }

    private func saveKey() {
        let key = keyField
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        saving = true
        Task {
            if await settings.saveKey(key, for: kind) { keyField = "" }
            saving = false
        }
    }

    private static func prompt(_ kind: ProviderKind) -> String {
        switch kind {
        case .anthropic: "sk-ant-…"
        case .openAI: "sk-…"
        case .gemini: "AIza…"
        case .ollama: ""
        }
    }
}
